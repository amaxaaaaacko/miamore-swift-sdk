import Foundation
import os

extension MiaMoreLogLevel {
  /// Severity order; `none` sits above everything so, as a threshold, it silences all messages.
  private var severity: Int {
    switch self {
    case .debug: 0
    case .info: 1
    case .warn: 2
    case .error: 3
    case .none: 4
    }
  }

  /// Whether a message at `level` is shown when `self` is the configured threshold.
  func allows(_ level: MiaMoreLogLevel) -> Bool {
    level != .none && level.severity >= severity
  }
}

/// SDK logging through `os.Logger` (Console.app, Xcode), filtered by `Configuration.logLevel`.
///
/// Messages are logged as public, so they must never carry customer data: describe errors with
/// `summary(of:)`, which drops URLs (their query holds the customer id) and response bodies.
@MainActor
enum MiaMoreLog {
  /// Threshold used before `configure()` has run.
  static let defaultThreshold: MiaMoreLogLevel = .info

  private static let logger = Logger(subsystem: "com.miamore.sdk", category: "MiaMoreSDK")

  /// Receives every message that passes the threshold; tests use it to see what the SDK logged.
  static var sink: ((MiaMoreLogLevel, String) -> Void)?

  static func log(_ level: MiaMoreLogLevel, _ message: @autoclosure () -> String) {
    let threshold = MiaMoreSDK.configuration?.logLevel ?? defaultThreshold
    guard threshold.allows(level) else { return }

    let text = message()
    sink?(level, text)
    switch level {
    case .debug: logger.debug("\(text, privacy: .public)")
    case .info: logger.info("\(text, privacy: .public)")
    case .warn: logger.warning("\(text, privacy: .public)")
    case .error: logger.error("\(text, privacy: .public)")
    case .none: break
    }
  }

  /// A description of `error` that is safe to log: no URLs, no response bodies.
  nonisolated static func summary(of error: Error) -> String {
    switch error {
    case let urlError as URLError:
      return "URLError(\(urlError.code.rawValue))"
    case let sdkError as MiaMoreSDK.SDKError:
      return sdkError.errorDescription ?? "SDKError"
    default:
      return String(describing: type(of: error))
    }
  }
}
