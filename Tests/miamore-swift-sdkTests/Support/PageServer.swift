#if os(macOS)
import Foundation
import Network

/// Serves one page on localhost: `WKWebView` does not go through `URLProtocol`.
final class PageServer: @unchecked Sendable {
  private let listener: NWListener
  let url: URL
  private let log = Log()
  /// Heads of the requests, as they came.
  var requests: [String] { log.lock.withLock { log.heads } }

  private final class Log: @unchecked Sendable {
    let lock = NSLock()
    var heads: [String] = []
  }

  init(status: Int = 200, html: String) async throws {
    let listener = try NWListener(using: .tcp, on: .any)
    let body = Data(html.utf8)
    let head = """
      HTTP/1.1 \(status) X\r
      Content-Type: text/html; charset=utf-8\r
      Content-Length: \(body.count)\r
      Connection: close\r
      \r

      """
    listener.newConnectionHandler = { [log] connection in
      connection.start(queue: .global())
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
        log.lock.withLock { log.heads.append(String(decoding: data ?? Data(), as: UTF8.self)) }
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
      }
    }
    let port: UInt16 = await withCheckedContinuation { ready in
      listener.stateUpdateHandler = { state in
        if case .ready = state {
          listener.stateUpdateHandler = nil
          ready.resume(returning: listener.port?.rawValue ?? 0)
        }
      }
      listener.start(queue: .global())
    }
    self.listener = listener
    url = URL(string: "http://localhost:\(port)")!
  }

  deinit { listener.cancel() }
}
#endif
