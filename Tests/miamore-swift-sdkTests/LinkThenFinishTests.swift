import Foundation
import Testing
@testable import miamore_swift_sdk

extension BackendRequestTests {
  /// A purchase must be linked before StoreKit is told it is finished: a finished transaction is never
  /// delivered again, so a failed link would be lost for good.
  @Suite struct LinkThenFinish {
    private static let linkPath = "/v1/sdk/link"
    private static let transactionId = "2000000123"

    private struct Outcome {
      let returned: Bool
      /// What the backend had received by the time `finish` was called; `nil` when it never was.
      let requestsBeforeFinish: [RecordedRequest]?

      var finished: Bool { requestsBeforeFinish != nil }
    }

    private actor FinishCall {
      private(set) var requests: [RecordedRequest]?
      func record(_ requests: [RecordedRequest]) { self.requests = requests }
    }

    /// Runs `linkThenFinish` against a canned `link` answer and reports whether `finish` was called.
    private static func run(linkStatus: Int) async -> Outcome {
      let backend = StubBackend([linkPath: (linkStatus, "{}")])
      let call = FinishCall()
      let returned = await backend.core().linkThenFinish(originalTransactionId: transactionId) {
        await call.record(backend.requests)
      }
      return Outcome(returned: returned, requestsBeforeFinish: await call.requests)
    }

    @Test func linksTheTransactionThenFinishesIt() async throws {
      let outcome = await Self.run(linkStatus: 200)

      #expect(outcome.finished)
      #expect(outcome.returned)
      let request = try #require(outcome.requestsBeforeFinish?.first)
      #expect(request.path == Self.linkPath)
      #expect(request.body["originalTransactionId"] as? String == Self.transactionId)
    }

    @Test func offlineLeavesTheTransactionUnfinishedForRetry() async {
      let outcome = await Self.run(linkStatus: StubBackend.offlineStatus)

      #expect(!outcome.finished)
      #expect(!outcome.returned)
    }

    @Test(arguments: [500, 502, 503, 408, 429])
    func retryableBackendFailureLeavesTheTransactionUnfinished(status: Int) async {
      let outcome = await Self.run(linkStatus: status)

      #expect(!outcome.finished)
      #expect(!outcome.returned)
    }

    /// A retry would fail the same way, and an unfinished transaction would come back on every launch.
    @Test(arguments: [400, 401, 403, 404, 409, 422])
    func permanentBackendFailureStillFinishesTheTransaction(status: Int) async {
      let outcome = await Self.run(linkStatus: status)

      #expect(outcome.finished)
      #expect(outcome.returned)
    }
  }
}
