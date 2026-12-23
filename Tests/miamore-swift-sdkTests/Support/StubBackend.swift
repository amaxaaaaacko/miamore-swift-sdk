import Foundation
@testable import miamore_swift_sdk

/// A request the SDK sent, as `StubBackend` saw it.
struct RecordedRequest: @unchecked Sendable {
  let url: URL
  let method: String
  let headers: [String: String]
  let body: [String: Any]
  let timeout: TimeInterval

  var path: String { url.path }

  var query: [String: String] {
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { _, last in last })
  }
}

/// A backend of one test: answers from canned responses keyed by path, records requests and SDK logs.
///
/// Every test makes its own, so tests share nothing and can run in parallel.
final class StubBackend: @unchecked Sendable {
  typealias CannedResponse = (status: Int, json: String)
  typealias LogEntry = (level: MiaMoreLogLevel, message: String, onMainThread: Bool)

  static let baseURL = URL(string: "https://stub.miamore.test")!
  static let bundleId = "com.example.app"
  static let apiKey = "sdk_key"
  static let customerUserId = "device-1"
  static let appAccountToken = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!
  /// A canned status that fails the request with `URLError(.notConnectedToInternet)` instead of answering.
  static let offlineStatus = -1

  private let lock = NSLock()
  private var cannedResponses: [String: CannedResponse]
  private var recordedRequests: [RecordedRequest] = []
  private var recordedLogs: [LogEntry] = []

  /// Unknown paths answer `404 {}`.
  init(_ responses: [String: CannedResponse] = [:]) {
    cannedResponses = responses
  }

  var requests: [RecordedRequest] { lock.withLock { recordedRequests } }
  var logs: [LogEntry] { lock.withLock { recordedLogs } }

  func respond(to path: String, with response: CannedResponse) {
    lock.withLock { cannedResponses[path] = response }
  }

  var transport: MiaMoreTransport {
    { try self.answer($0) }
  }

  func core(
    customerUserId: String = StubBackend.customerUserId,
    environment: MiaMoreEnvironment = .prod,
    storage: MiaMoreStorage = .standard
  ) -> MiaMoreCore {
    MiaMoreCore(
      configuration: MiaMoreSDK.Configuration(
        baseURL: Self.baseURL,
        bundleId: Self.bundleId,
        apiKey: Self.apiKey,
        customerUserId: customerUserId,
        appAccountToken: Self.appAccountToken,
        environment: environment,
        logLevel: .info
      ),
      storage: storage,
      transport: transport,
      logSink: { level, message in
        let entry = (level, message, Thread.isMainThread)
        self.lock.withLock { self.recordedLogs.append(entry) }
      }
    )
  }

  private func answer(_ request: URLRequest) throws -> (Data, URLResponse) {
    guard let url = request.url else { throw URLError(.badURL) }

    let recorded = RecordedRequest(
      url: url,
      method: request.httpMethod ?? "GET",
      headers: request.allHTTPHeaderFields ?? [:],
      body: request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:],
      timeout: request.timeoutInterval
    )
    let canned = lock.withLock {
      recordedRequests.append(recorded)
      return cannedResponses[url.path]
    }
    let (status, json) = canned ?? (404, "{}")
    guard status != Self.offlineStatus else { throw URLError(.notConnectedToInternet) }
    guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else {
      throw URLError(.badServerResponse)
    }
    return (Data(json.utf8), response)
  }
}
