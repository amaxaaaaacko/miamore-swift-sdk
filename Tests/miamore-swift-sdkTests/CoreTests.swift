import Foundation
import Testing
@testable import miamore_swift_sdk

/// Runs `body` with a storage of its own, so a test never touches `UserDefaults.standard`.
@MainActor
private func withTemporaryStorage(_ body: @MainActor (MiaMoreStorage, UserDefaults) async throws -> Void) async throws {
  let suiteName = "miamore.tests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suiteName))
  defer { defaults.removePersistentDomain(forName: suiteName) }
  try await body(MiaMoreStorage(defaults: defaults), defaults)
}

@MainActor @Suite struct StorageTests {
  @Test func appAccountTokenIsCreatedOnceAndKept() async throws {
    try await withTemporaryStorage { storage, defaults in
      let token = storage.loadOrCreateAppAccountToken()

      #expect(storage.loadOrCreateAppAccountToken() == token)
      #expect(defaults.string(forKey: "com.miamore.sdk.appAccountToken") == token.uuidString)
    }
  }

  /// Released apps already hold values under these keys; renaming one would change the user's token.
  @Test func valuesOfReleasedVersionsAreRead() async throws {
    try await withTemporaryStorage { storage, defaults in
      defaults.set(StubBackend.appAccountToken.uuidString, forKey: "com.miamore.sdk.appAccountToken")
      defaults.set(1000.0, forKey: "miamore.lastAppOpenSentAt.com.example.app")

      #expect(storage.loadOrCreateAppAccountToken() == StubBackend.appAccountToken)
      #expect(storage.lastAppOpen(bundleId: "com.example.app") == Date(timeIntervalSince1970: 1000))
      #expect(storage.lastAppOpen(bundleId: "com.other.app") == nil)
    }
  }
}

@MainActor @Suite struct AppOpenAutoTrackerTests {
  private static let start = Date(timeIntervalSince1970: 1_800_000_000)
  private static let halfHour: TimeInterval = 30 * 60

  @Test func sendsAtMostOnceInThirtyMinutes() async throws {
    try await withTemporaryStorage { storage, _ in
      let backend = StubBackend([appOpenPath: (200, "{}")])
      let core = backend.core(storage: storage)
      let tracker = MiaMoreAppOpenAutoTracker(currentCore: { core })

      await tracker.sendIfNeeded(now: Self.start)
      await tracker.sendIfNeeded(now: Self.start.addingTimeInterval(Self.halfHour - 1))
      #expect(backend.requests.count == 1)

      await tracker.sendIfNeeded(now: Self.start.addingTimeInterval(Self.halfHour))
      #expect(backend.requests.count == 2)
    }
  }

  @Test func aFailedEventIsLoggedAndSentAgainOnTheNextActivation() async throws {
    try await withTemporaryStorage { storage, _ in
      let backend = StubBackend([appOpenPath: (503, "{}")])
      let core = backend.core(storage: storage)
      let tracker = MiaMoreAppOpenAutoTracker(currentCore: { core })

      await tracker.sendIfNeeded(now: Self.start)
      #expect(backend.logs.map(\.level) == [.warn])

      backend.respond(to: appOpenPath, with: (200, "{}"))
      await tracker.sendIfNeeded(now: Self.start.addingTimeInterval(1))
      #expect(backend.requests.count == 2)
    }
  }

  @Test func usesTheCustomerOfTheLatestConfiguration() async throws {
    try await withTemporaryStorage { storage, _ in
      let backend = StubBackend([appOpenPath: (200, "{}")])
      var core = backend.core(customerUserId: "first", storage: storage)
      let tracker = MiaMoreAppOpenAutoTracker(currentCore: { core })

      await tracker.sendIfNeeded(now: Self.start)
      core = backend.core(customerUserId: "second", storage: storage)
      await tracker.sendIfNeeded(now: Self.start.addingTimeInterval(Self.halfHour))

      #expect(backend.requests.map { $0.body["customerUserId"] as? String } == ["first", "second"])
    }
  }
}

@MainActor @Suite struct CoreIsolationTests {
  /// The log sink runs wherever the core's own code runs.
  @Test func coreLeavesTheMainThreadWhenCalledFromIt() async throws {
    let backend = StubBackend(["/v1/sdk/link": (503, "{}")])

    await backend.core().linkThenFinish(originalTransactionId: "1") {}

    let entry = try #require(backend.logs.first)
    #expect(!entry.onMainThread)
  }
}

/// The only suite that touches the process-wide state of `MiaMoreSDK`, hence serialized.
@MainActor @Suite(.serialized) struct FacadeTests {
  @Test func callsBeforeConfigureThrowNotConfigured() async {
    MiaMoreSDK.core = nil

    let error = await #expect(throws: MiaMoreSDK.SDKError.self) {
      _ = try await MiaMoreSDK.getPaywall(placement: "main")
    }
    guard case .notConfigured = error else {
      Issue.record("Expected notConfigured, got \(String(describing: error))")
      return
    }
    #expect(MiaMoreSDK.configuration == nil)
  }

  @Test func everyNetworkCallReachesTheConfiguredBackend() async throws {
    let status = #"{"is_active":true}"#
    let paywall = #"{"app_bundle_id":"a","customer_user_id":"c","paywall":{"paywall_id":"p","name":"n","products":[]}}"#
    let ok = (status: 200, json: "{}")
    let backend = StubBackend([
      "/v1/sdk/paywall": (200, paywall), "/v1/sdk/subscriptionStatus": (200, status), "/v1/sdk/link": ok,
      "/v1/sdk/webClaim": ok, "/v1/sdk/attribution": ok, appOpenPath: ok, "/v1/sdk/pushToken": ok,
      "/v1/sdk/pushOpened": ok,
    ])
    MiaMoreSDK.core = backend.core()
    defer { MiaMoreSDK.core = nil }

    _ = try await MiaMoreSDK.getPaywall(placement: "main")
    _ = try await MiaMoreSDK.getSubscriptionStatus()
    try await MiaMoreSDK.link(originalTransactionId: "1", environment: .sandbox)
    _ = try await MiaMoreSDK.claimWebPurchase(email: "a@b.c")
    try await MiaMoreSDK.setIntegrationIdentifier(appsflyerId: "af")
    try await MiaMoreSDK.setIntegrationIdentifier(firebaseAppInstanceId: "fb")
    try await MiaMoreSDK.trackAppOpen()
    try await MiaMoreSDK.setPushToken(Data([0x00, 0xAB, 0x10, 0xFF]), environment: .sandbox)
    try await MiaMoreSDK.trackPushOpened(messageId: "m")

    let requests = backend.requests
    #expect(requests.map(\.path) == [
      "/v1/sdk/paywall", "/v1/sdk/subscriptionStatus", "/v1/sdk/link", "/v1/sdk/webClaim",
      "/v1/sdk/subscriptionStatus", "/v1/sdk/attribution", "/v1/sdk/attribution", appOpenPath,
      "/v1/sdk/pushToken", "/v1/sdk/pushOpened",
    ])
    #expect(requests[2].body["environment"] as? String == "SANDBOX")
    #expect(requests[5].body["appsflyerId"] as? String == "af")
    #expect(requests[6].body["firebaseAppInstanceId"] as? String == "fb")
    #expect(requests[8].body["token"] as? String == "00ab10ff")
  }

  /// `configure()` runs after the tracker has started, so it only swaps the configuration and sends nothing.
  @Test func startTracksAppOpenAndConfigureReplacesTheConfiguration() async throws {
    try await withTemporaryStorage { storage, _ in
      let backend = StubBackend([appOpenPath: (200, "{}")])
      defer { MiaMoreSDK.core = nil }

      MiaMoreSDK.start(backend.core(storage: storage))
      let deadline = Date().addingTimeInterval(5)
      while backend.requests.isEmpty, Date() < deadline {
        try await Task.sleep(nanoseconds: 5_000_000)
      }
      #expect(backend.requests.map(\.path) == [appOpenPath])

      MiaMoreSDK.configure(
        baseURL: StubBackend.baseURL,
        bundleId: "com.second.app",
        apiKey: "key-2",
        customerUserId: "device-2",
        appAccountToken: StubBackend.appAccountToken,
        environment: .sandbox,
        logLevel: .error
      )
      let configuration = try #require(MiaMoreSDK.configuration)
      #expect(configuration.baseURL == StubBackend.baseURL)
      #expect(configuration.bundleId == "com.second.app")
      #expect(configuration.apiKey == "key-2")
      #expect(configuration.customerUserId == "device-2")
      #expect(configuration.appAccountToken == StubBackend.appAccountToken)
      #expect(configuration.environment == .sandbox)
      #expect(configuration.logLevel == .error)
    }
  }
}

private let appOpenPath = "/v1/sdk/appOpen"
