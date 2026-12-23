import Foundation
import Testing
@testable import miamore_swift_sdk

@Suite struct PushEnvironmentTests {
  /// An `embedded.mobileprovision` is a signed envelope with the XML plist in the middle.
  private static func profile(aps: String?) -> Data {
    let entitlements = aps.map { "<key>aps-environment</key><string>\($0)</string>" } ?? ""
    let plist = """
      <?xml version="1.0" encoding="UTF-8"?>
      <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
      <plist version="1.0"><dict><key>Name</key><string>Test</string>
      <key>Entitlements</key><dict>\(entitlements)</dict></dict></plist>
      """
    return Data([0x30, 0x82, 0xFF, 0x00]) + plist.data(using: .utf8)! + Data([0x00, 0xA0, 0x82])
  }

  @Test func developmentProfileIsSandbox() {
    #expect(MiaMorePushEnvironment.fromProvisioningProfile(Self.profile(aps: "development")) == .sandbox)
  }

  @Test func productionProfileIsProduction() {
    #expect(MiaMorePushEnvironment.fromProvisioningProfile(Self.profile(aps: "production")) == .production)
  }

  @Test func noProfileOrNoEntitlementIsProduction() {
    #expect(MiaMorePushEnvironment.fromProvisioningProfile(nil) == .production)
    #expect(MiaMorePushEnvironment.fromProvisioningProfile(Self.profile(aps: nil)) == .production)
    #expect(MiaMorePushEnvironment.fromProvisioningProfile(Data("garbage".utf8)) == .production)
  }
}

extension BackendRequestTests {
  @Suite struct Push {
    private static let tokenPath = "/v1/sdk/pushToken"
    private static let openedPath = "/v1/sdk/pushOpened"

    @Test func tokenGoesWithIdentityAndDevice() async throws {
      let backend = StubBackend([Self.tokenPath: (200, #"{"ok":true}"#)])

      try await backend.core().setPushToken("00ab10ff", enabled: true, environment: .sandbox, deviceId: "idfv")

      let request = try #require(backend.requests.first)
      #expect(request.path == Self.tokenPath)
      #expect(request.method == "POST")
      #expect(request.headers["Authorization"] == "Bearer \(StubBackend.apiKey)")
      #expect(request.body["bundleId"] as? String == StubBackend.bundleId)
      #expect(request.body["customerUserId"] as? String == StubBackend.customerUserId)
      #expect(request.body["token"] as? String == "00ab10ff")
      #expect(request.body["platform"] as? String == "ios")
      #expect(request.body["provider"] as? String == "apns")
      #expect(request.body["environment"] as? String == "sandbox")
      #expect(request.body["enabled"] as? Bool == true)
      #expect(request.body["locale"] as? String == Locale.current.identifier)
      #expect(request.body["deviceId"] as? String == "idfv")
    }

    @Test func disabledTokenSaysSoAndAMissingDeviceIdIsLeftOut() async throws {
      let backend = StubBackend([Self.tokenPath: (200, #"{"ok":true}"#)])

      try await backend.core().setPushToken("abcd", enabled: false, environment: .production, deviceId: nil)

      let request = try #require(backend.requests.first)
      #expect(request.body["enabled"] as? Bool == false)
      #expect(request.body["environment"] as? String == "production")
      #expect(!request.body.keys.contains("deviceId"))
    }

    @Test func backendRejectionIsLoggedAndThrown() async throws {
      let backend = StubBackend([Self.openedPath: (404, #"{"error":"unknown_message"}"#)])

      let error = await #expect(throws: MiaMoreSDK.SDKError.self) {
        try await backend.core().trackPushOpened(messageId: "m")
      }
      #expect(error?.backendCode == "unknown_message")
      #expect(backend.logs.map(\.level) == [.warn])
    }
  }
}

extension FacadeTests {
  private static let messageId = "3f2b8c1e-4d5a-4b6c-9e7f-0a1b2c3d4e5f"

  @Test func openedPushSendsTheMessageId() async throws {
    let backend = StubBackend(["/v1/sdk/pushOpened": (200, #"{"ok":true}"#)])
    MiaMoreSDK.core = backend.core()
    defer { MiaMoreSDK.core = nil }

    let recorded = try await MiaMoreSDK.trackPushOpened(userInfo: [
      "aps": ["alert": ["title": "Hi"]], MiaMoreSDK.pushMessageIdKey: Self.messageId,
    ])

    #expect(recorded)
    let request = try #require(backend.requests.first)
    #expect(request.body as? [String: String] == ["bundleId": StubBackend.bundleId, "messageId": Self.messageId])
  }

  @Test func foreignPushIsIgnored() async throws {
    let backend = StubBackend()
    MiaMoreSDK.core = backend.core()
    defer { MiaMoreSDK.core = nil }

    let recorded = try await MiaMoreSDK.trackPushOpened(userInfo: ["aps": ["alert": "Other SDK"]])

    #expect(!recorded)
    #expect(backend.requests.isEmpty)
  }
}
