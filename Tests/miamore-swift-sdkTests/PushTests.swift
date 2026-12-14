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
  @MainActor @Suite struct Push {
    private static let tokenPath = "/v1/sdk/pushToken"
    private static let openedPath = "/v1/sdk/pushOpened"
    private static let messageId = "3f2b8c1e-4d5a-4b6c-9e7f-0a1b2c3d4e5f"

    init() {
      StubbedSDK.configure(responses: [Self.tokenPath: (200, #"{"ok":true}"#), Self.openedPath: (200, #"{"ok":true}"#)])
    }

    private static func sent(_ path: String) throws -> RecordedRequest {
      try #require(StubURLProtocol.requestsExceptAppOpen.first { $0.path == path })
    }

    @Test func deviceTokenGoesAsHexWithIdentity() async throws {
      try await MiaMoreSDK.setPushToken(Data([0x00, 0xAB, 0x10, 0xFF]), environment: .sandbox)

      let request = try Self.sent(Self.tokenPath)
      #expect(request.method == "POST")
      #expect(request.headers["Authorization"] == "Bearer \(StubbedSDK.apiKey)")
      #expect(request.body["bundleId"] as? String == StubbedSDK.bundleId)
      #expect(request.body["customerUserId"] as? String == StubbedSDK.customerUserId)
      #expect(request.body["token"] as? String == "00ab10ff")
      #expect(request.body["platform"] as? String == "ios")
      #expect(request.body["provider"] as? String == "apns")
      #expect(request.body["environment"] as? String == "sandbox")
      #expect(request.body["enabled"] as? Bool == true)
    }

    @Test func disabledTokenSaysSo() async throws {
      try await MiaMoreSDK.setPushToken("abcdef0123456789", enabled: false, environment: .production)

      let request = try Self.sent(Self.tokenPath)
      #expect(request.body["enabled"] as? Bool == false)
      #expect(request.body["environment"] as? String == "production")
    }

    @Test func openedPushSendsTheMessageId() async throws {
      let recorded = try await MiaMoreSDK.trackPushOpened(userInfo: [
        "aps": ["alert": ["title": "Hi"]], MiaMoreSDK.pushMessageIdKey: Self.messageId,
      ])

      #expect(recorded)
      let request = try Self.sent(Self.openedPath)
      #expect(request.body["bundleId"] as? String == StubbedSDK.bundleId)
      #expect(request.body["messageId"] as? String == Self.messageId)
    }

    @Test func foreignPushIsIgnored() async throws {
      let recorded = try await MiaMoreSDK.trackPushOpened(userInfo: ["aps": ["alert": "Other SDK"]])

      #expect(!recorded)
      #expect(StubURLProtocol.requestsExceptAppOpen.isEmpty)
    }

    @Test func backendRejectionIsThrown() async throws {
      StubbedSDK.configure(responses: [Self.openedPath: (404, #"{"error":"unknown_message"}"#)])

      let error = await #expect(throws: MiaMoreSDK.SDKError.self) {
        try await MiaMoreSDK.trackPushOpened(messageId: Self.messageId)
      }
      #expect(error?.backendCode == "unknown_message")
    }
  }
}
