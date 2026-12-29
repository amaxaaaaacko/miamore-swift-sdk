import Foundation
import Testing
@testable import miamore_swift_sdk

/// Characterization tests for the shape of every backend request.
///
/// Each test talks to its own `StubBackend` through its own `MiaMoreCore`.
@Suite struct BackendRequestTests {
  private static let jsonContentType = "application/json"
  private static let bearer = "Bearer \(StubBackend.apiKey)"

  private static func expectJSONPost(_ request: RecordedRequest) {
    #expect(request.method == "POST")
    #expect(request.headers["Authorization"] == bearer)
    #expect(request.headers["Content-Type"] == jsonContentType)
    #expect(request.headers["Accept"] == jsonContentType)
  }

  private static func expectGet(_ request: RecordedRequest) {
    #expect(request.method == "GET")
    #expect(request.headers["Authorization"] == bearer)
    #expect(request.headers["Accept"] == jsonContentType)
  }

  // MARK: - Paywall

  @Suite struct Paywall {
    private static let path = "/v1/sdk/paywall"
    private static let response = """
      {
        "app_bundle_id": "com.example.app",
        "customer_user_id": "device-1",
        "placement": "onboarding",
        "assignment": { "experiment_id": "exp_1", "variant_id": "b", "bucket": 42 },
        "paywall": {
          "paywall_id": "pw_1",
          "name": "Main",
          "products": [
            { "product_id": "com.example.year", "sort": 1, "billing_plan_type": "monthly" },
            { "product_id": "com.example.week" }
          ]
        }
      }
      """

    private let backend = StubBackend([Self.path: (200, Self.response)])

    @Test func placementRequestSendsIdentityAndDecodesThePaywall() async throws {
      let result = try await backend.core().getPaywall(placement: "onboarding")

      let request = try #require(backend.requests.first)
      BackendRequestTests.expectGet(request)
      #expect(request.path == Self.path)
      #expect(request.query == [
        "bundleId": StubBackend.bundleId,
        "customerUserId": StubBackend.customerUserId,
        "placement": "onboarding",
      ])
      #expect(result.paywall.paywallId == "pw_1")
      #expect(result.assignment?.bucket == 42)
      #expect(result.paywall.products.map(\.productId) == ["com.example.year", "com.example.week"])
      #expect(result.paywall.products[0].billingPlanType == .monthlyCommitment)
      #expect(result.paywall.products[1].billingPlanType == nil)
      #expect(result.paywall.products[1].sort == nil)
    }

    @Test func nilAndEmptySelectorsAreLeftOutOfTheQuery() async throws {
      _ = try await backend.core().getPaywall(placement: "", paywallId: "pw_1", experimentId: nil)

      let request = try #require(backend.requests.first)
      #expect(request.query == [
        "bundleId": StubBackend.bundleId,
        "customerUserId": StubBackend.customerUserId,
        "paywallId": "pw_1",
      ])
    }

    @Test func non2xxThrowsHTTPErrorWithTheBody() async throws {
      let backend = StubBackend([Self.path: (500, #"{"error":"boom"}"#)])

      let error = await #expect(throws: MiaMoreSDK.SDKError.self) {
        _ = try await backend.core().getPaywall(placement: "onboarding")
      }
      guard case .httpError(let status, let body) = error else {
        Issue.record("Expected httpError, got \(String(describing: error))")
        return
      }
      #expect(status == 500)
      #expect(body == #"{"error":"boom"}"#)
    }
  }

  // MARK: - Link

  @Suite struct Link {
    private static let path = "/v1/sdk/link"

    @Test func sendsTransactionWithConfiguredEnvironmentAndToken() async throws {
      let backend = StubBackend([Self.path: (200, "{}")])
      let core = backend.core(environment: .sandbox)

      try await core.link(originalTransactionId: "2000000123")

      let request = try #require(backend.requests.first)
      BackendRequestTests.expectJSONPost(request)
      #expect(request.path == Self.path)
      #expect(request.body as? [String: String] == [
        "bundleId": StubBackend.bundleId,
        "customerUserId": StubBackend.customerUserId,
        "appAccountToken": StubBackend.appAccountToken.uuidString,
        "environment": "SANDBOX",
        "originalTransactionId": "2000000123",
      ])
    }

    @Test func explicitEnvironmentOverridesTheConfiguredOne() async throws {
      let backend = StubBackend([Self.path: (200, "{}")])
      let core = backend.core(environment: .prod)

      try await core.link(originalTransactionId: "1", environment: .sandbox)

      let request = try #require(backend.requests.first)
      #expect(request.body["environment"] as? String == "SANDBOX")
    }

    @Test func non2xxThrows() async throws {
      let backend = StubBackend([Self.path: (409, #"{"error":"conflict"}"#)])

      await #expect(throws: MiaMoreSDK.SDKError.self) {
        try await backend.core().link(originalTransactionId: "1")
      }
    }
  }

  // MARK: - Attribution

  @Suite struct Attribution {
    private static let path = "/v1/sdk/attribution"

    private let backend = StubBackend([Self.path: (200, "{}")])

    @Test func sendsAppsFlyerIdAndNestedPayload() async throws {
      let payload = MiaMoreAttributionPayload(raw: ["media_source": "tiktok", "is_first_launch": true])

      try await sendAttribution(to: backend, appsflyerId: "af-1", payload: payload)

      let request = try #require(backend.requests.first)
      BackendRequestTests.expectJSONPost(request)
      #expect(request.path == Self.path)
      #expect(Set(request.body.keys) == ["bundleId", "customerUserId", "appsflyerId", "payload"])
      #expect(request.body["appsflyerId"] as? String == "af-1")
      let sentPayload = try #require(request.body["payload"] as? [String: Any])
      #expect(sentPayload["media_source"] as? String == "tiktok")
      #expect(sentPayload["is_first_launch"] as? Bool == true)
    }

    @Test func changingThePayloadLaterDoesNotChangeTheRequest() throws {
      let nested = NSMutableDictionary(dictionary: ["campaign": "before"])
      let request = try backend.core().attributionRequest(payload: MiaMoreAttributionPayload(raw: ["data": nested]))

      nested["campaign"] = "after"

      let data = try #require(request.body)
      let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
      let payload = try #require(body["payload"] as? [String: Any])
      #expect(payload["data"] as? [String: String] == ["campaign": "before"])
    }

    @Test func firebaseIdentifierSendsOnlyThatId() async throws {
      try await sendAttribution(to: backend, firebaseAppInstanceId: "fb-1", payload: nil)

      let request = try #require(backend.requests.first)
      #expect(request.body as? [String: String] == [
        "bundleId": StubBackend.bundleId,
        "customerUserId": StubBackend.customerUserId,
        "firebaseAppInstanceId": "fb-1",
      ])
    }

    @Test func appsFlyerIdentifierSendsOnlyThatId() async throws {
      try await sendAttribution(to: backend, appsflyerId: "af-2", payload: nil)

      let request = try #require(backend.requests.first)
      #expect(Set(request.body.keys) == ["bundleId", "customerUserId", "appsflyerId"])
    }
  }

  // MARK: - App open

  @Suite struct AppOpen {
    private let backend = StubBackend(["/v1/sdk/appOpen": (200, "{}")])

    @Test func sendsIdentityTimestampAndTimezoneOffset() async throws {
      try await backend.core().trackAppOpen()

      let requests = backend.requests
      #expect(requests.count == 1)
      for request in requests {
        BackendRequestTests.expectJSONPost(request)
        #expect(Set(request.body.keys) == ["bundleId", "customerUserId", "openedAt", "tzOffsetMin"])
        #expect(request.body["bundleId"] as? String == StubBackend.bundleId)
        #expect(request.body["customerUserId"] as? String == StubBackend.customerUserId)
        #expect(request.body["tzOffsetMin"] as? Int == TimeZone.current.secondsFromGMT() / 60)
        let openedAt = try #require(request.body["openedAt"] as? String)
        #expect(ISO8601DateFormatter().date(from: openedAt) != nil)
      }
    }
  }

  // MARK: - Subscription status

  @Suite struct SubscriptionStatus {
    private static let path = "/v1/sdk/subscriptionStatus"

    @Test func sendsIdentityAndDecodesTheStatus() async throws {
      let backend = StubBackend([
        Self.path: (200, #"{"is_active":true,"environment":"PROD","original_transaction_id":"1000","source":"app_store"}"#),
      ])

      let status = try await backend.core().getSubscriptionStatus()

      let request = try #require(backend.requests.first)
      BackendRequestTests.expectGet(request)
      #expect(request.query == ["bundleId": StubBackend.bundleId, "customerUserId": StubBackend.customerUserId])
      #expect(status.isActive)
      #expect(status.source == .appStore)
      #expect(status.originalTransactionId == "1000")
    }

    @Test func notLinkedIsAnInactiveStatusInTheConfiguredEnvironment() async throws {
      let backend = StubBackend([Self.path: (404, #"{"error":"not_linked"}"#)])
      let core = backend.core(environment: .sandbox)

      let status = try await core.getSubscriptionStatus()

      #expect(!status.isActive)
      #expect(status.environment == .sandbox)
      #expect(status.originalTransactionId == "")
      #expect(status.source == nil)
      #expect(status.expiresAt == nil)
    }

    @Test func other404Throws() async throws {
      let backend = StubBackend([Self.path: (404, #"{"error":"app_not_found"}"#)])

      let error = await #expect(throws: MiaMoreSDK.SDKError.self) {
        _ = try await backend.core().getSubscriptionStatus()
      }
      guard case .httpError(let status, _) = error else {
        Issue.record("Expected httpError, got \(String(describing: error))")
        return
      }
      #expect(status == 404)
    }
  }

  // MARK: - Web claim

  @Suite struct ClaimWebPurchase {
    @Test func claimSendsTheEmailThenReturnsTheRefreshedStatus() async throws {
      let backend = StubBackend([
        "/v1/sdk/webClaim": (200, #"{"ok":true,"found":true,"is_active":true}"#),
        "/v1/sdk/subscriptionStatus": (200, #"{"is_active":true,"environment":"PROD","original_transaction_id":"","source":"web","provider":"paddle","customer_email":"buyer@example.com"}"#),
      ])

      let result = try await backend.core().claimWebPurchase(email: "Buyer@Example.com")

      #expect(result.found)
      #expect(result.status.isActive)
      #expect(result.status.customerEmail == "buyer@example.com")
      let requests = backend.requests
      #expect(requests.map(\.path) == ["/v1/sdk/webClaim", "/v1/sdk/subscriptionStatus"])
      BackendRequestTests.expectJSONPost(requests[0])
      #expect(requests[0].body as? [String: String] == [
        "bundleId": StubBackend.bundleId,
        "customerUserId": StubBackend.customerUserId,
        "email": "Buyer@Example.com",
      ])
    }

    @Test func missingFoundFlagMeansNotFound() async throws {
      let backend = StubBackend([
        "/v1/sdk/webClaim": (200, "{}"),
        "/v1/sdk/subscriptionStatus": (404, #"{"error":"not_linked"}"#),
      ])

      let result = try await backend.core().claimWebPurchase(email: "nobody@example.com")

      #expect(!result.found)
      #expect(!result.status.isActive)
    }

    @Test func anInvalidEmailThrowsTheBackendError() async throws {
      let backend = StubBackend(["/v1/sdk/webClaim": (400, #"{"error":"invalid_email"}"#)])

      await #expect(throws: MiaMoreSDK.SDKError.self) {
        _ = try await backend.core().claimWebPurchase(email: "not-an-email")
      }
      #expect(backend.requests.map(\.path) == ["/v1/sdk/webClaim"])
    }
  }
}

/// What `MiaMoreSDK.updateAttribution` does with the current core.
func sendAttribution(
  to backend: StubBackend,
  appsflyerId: String? = nil,
  firebaseAppInstanceId: String? = nil,
  payload: MiaMoreAttributionPayload?
) async throws {
  let core = backend.core()
  let request = try core.attributionRequest(
    appsflyerId: appsflyerId,
    firebaseAppInstanceId: firebaseAppInstanceId,
    payload: payload
  )
  try await core.client.send(request)
}
