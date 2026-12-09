import Foundation
import Testing
@testable import miamore_swift_sdk

@Suite struct SDKErrorTests {
  @Test func backendCodeComesFromTheErrorField() {
    let error = MiaMoreSDK.SDKError.httpError(status: 400, body: #"{"error":"invalid_email"}"#)
    #expect(error.backendCode == "invalid_email")
  }

  @Test(arguments: [nil, "", "Internal Server Error", #"{"message":"boom"}"#, #"{"error":42}"#])
  func backendCodeIsNilWithoutAStringErrorField(body: String?) {
    #expect(MiaMoreSDK.SDKError.httpError(status: 500, body: body).backendCode == nil)
  }

  @Test func nonHTTPErrorsHaveNoBackendCode() {
    #expect(MiaMoreSDK.SDKError.notConfigured.backendCode == nil)
    #expect(MiaMoreSDK.SDKError.invalidResponse.backendCode == nil)
  }

  @Test func httpErrorDescriptionNamesStatusAndCode() throws {
    let error: Error = MiaMoreSDK.SDKError.httpError(status: 400, body: #"{"error":"invalid_email"}"#)
    let description = try #require((error as? LocalizedError)?.errorDescription)
    #expect(description.contains("400"))
    #expect(description.contains("invalid_email"))
  }

  @Test func everyCaseHasADescription() {
    let errors: [MiaMoreSDK.SDKError] = [
      .notConfigured, .invalidBaseURL, .invalidResponse, .httpError(status: 503, body: nil),
    ]
    for error in errors {
      #expect(error.errorDescription?.isEmpty == false)
    }
  }
}

@Suite struct LogLevelTests {
  @Test func warnThresholdShowsOnlyWarningsAndErrors() {
    let threshold = MiaMoreLogLevel.warn
    #expect(!threshold.allows(.debug))
    #expect(!threshold.allows(.info))
    #expect(threshold.allows(.warn))
    #expect(threshold.allows(.error))
  }

  @Test func debugThresholdShowsEverything() {
    for level in [MiaMoreLogLevel.debug, .info, .warn, .error] {
      #expect(MiaMoreLogLevel.debug.allows(level))
    }
  }

  @Test func noneThresholdShowsNothing() {
    for level in [MiaMoreLogLevel.debug, .info, .warn, .error, .none] {
      #expect(!MiaMoreLogLevel.none.allows(level))
    }
  }
}

@Suite struct ErrorSummaryTests {
  /// A `URLError` carries the failing URL, whose query holds the customer id; logs must not.
  @Test func urlErrorSummaryLeavesOutTheURL() {
    let url = URL(string: "https://api.test/v1/sdk/paywall?customerUserId=secret-user")!
    let error = URLError(.notConnectedToInternet, userInfo: [NSURLErrorFailingURLErrorKey: url])
    let summary = MiaMoreLog.summary(of: error)
    #expect(!summary.contains("secret-user"))
    #expect(summary.contains(String(URLError.Code.notConnectedToInternet.rawValue)))
  }

  @Test func httpErrorSummaryLeavesOutTheBody() {
    let error = MiaMoreSDK.SDKError.httpError(status: 400, body: #"{"error":"invalid_email","email":"a@b.c"}"#)
    let summary = MiaMoreLog.summary(of: error)
    #expect(summary.contains("invalid_email"))
    #expect(!summary.contains("a@b.c"))
  }
}

extension BackendRequestTests {
  @MainActor @Suite struct ErrorsFromTheBackend {
    @Test func invalidEmailClaimExposesTheBackendCode() async throws {
      StubbedSDK.configure(responses: ["/v1/sdk/webClaim": (400, #"{"error":"invalid_email"}"#)])

      let error = await #expect(throws: MiaMoreSDK.SDKError.self) {
        _ = try await MiaMoreSDK.claimWebPurchase(email: "not-an-email")
      }
      #expect(error?.backendCode == "invalid_email")
    }
  }

  /// Failures the SDK recovers from on its own must still be visible in the logs.
  @MainActor @Suite struct LoggedFailures {
    private static let linkPath = "/v1/sdk/link"

    /// Captures what the SDK logs while `body` runs.
    private static func logs(during body: () async -> Void) async -> [(MiaMoreLogLevel, String)] {
      var captured: [(MiaMoreLogLevel, String)] = []
      MiaMoreLog.sink = { level, message in captured.append((level, message)) }
      defer { MiaMoreLog.sink = nil }
      await body()
      return captured
    }

    private static func linkLogs(status: Int) async -> [(MiaMoreLogLevel, String)] {
      StubbedSDK.configure(responses: [linkPath: (status, "{}")])
      return await logs {
        await MiaMoreSDK.linkThenFinish(originalTransactionId: "2000000123") {}
      }.filter { $0.1.contains("2000000123") }
    }

    @Test func retryableLinkFailureIsAWarning() async throws {
      let entry = try #require(await Self.linkLogs(status: 503).first)
      #expect(entry.0 == .warn)
      #expect(entry.1.contains("503"))
    }

    @Test func permanentLinkFailureIsAnError() async throws {
      let entry = try #require(await Self.linkLogs(status: 400).first)
      #expect(entry.0 == .error)
      #expect(entry.1.contains("400"))
    }

    @Test func successfulLinkLogsNoFailure() async {
      let entries = await Self.linkLogs(status: 200)
      #expect(entries.allSatisfy { $0.0 != .warn && $0.0 != .error })
    }
  }
}
