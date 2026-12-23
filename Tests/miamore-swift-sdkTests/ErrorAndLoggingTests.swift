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
  @Suite struct ErrorsFromTheBackend {
    @Test func invalidEmailClaimExposesTheBackendCode() async throws {
      let backend = StubBackend(["/v1/sdk/webClaim": (400, #"{"error":"invalid_email"}"#)])

      let error = await #expect(throws: MiaMoreSDK.SDKError.self) {
        _ = try await backend.core().claimWebPurchase(email: "not-an-email")
      }
      #expect(error?.backendCode == "invalid_email")
    }
  }

  /// Failures the SDK recovers from on its own must still be visible in the logs.
  @Suite struct LoggedFailures {
    private static let linkPath = "/v1/sdk/link"

    private static func linkLogs(status: Int) async -> [StubBackend.LogEntry] {
      let backend = StubBackend([linkPath: (status, "{}")])
      await backend.core().linkThenFinish(originalTransactionId: "2000000123") {}
      return backend.logs
    }

    @Test func retryableLinkFailureIsAWarning() async throws {
      let entry = try #require(await Self.linkLogs(status: 503).first)
      #expect(entry.level == .warn)
      #expect(entry.message.contains("503"))
    }

    @Test func permanentLinkFailureIsAnError() async throws {
      let entry = try #require(await Self.linkLogs(status: 400).first)
      #expect(entry.level == .error)
      #expect(entry.message.contains("400"))
    }

    @Test func successfulLinkLogsNoFailure() async {
      let entries = await Self.linkLogs(status: 200)
      #expect(entries.isEmpty)
    }
  }
}
