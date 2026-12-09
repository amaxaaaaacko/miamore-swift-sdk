import Foundation

extension MiaMoreSDK.SDKError: LocalizedError {
  /// The backend's machine-readable error code, e.g. `invalid_email` or `not_linked`.
  ///
  /// Read from the `error` string of a JSON error body; `nil` for non-HTTP errors and for bodies without one.
  public var backendCode: String? {
    guard case .httpError(_, let body?) = self else { return nil }
    return MiaMoreHTTP.backendErrorCode(in: Data(body.utf8))
  }

  public var errorDescription: String? {
    switch self {
    case .notConfigured:
      return "MiaMoreSDK is not configured. Call MiaMoreSDK.configure(...) first."
    case .invalidBaseURL:
      return "MiaMoreSDK baseURL is not a valid URL."
    case .invalidResponse:
      return "MiaMore backend returned a non-HTTP response."
    case .httpError(let status, _):
      let code = backendCode.map { ": \($0)" } ?? ""
      return "MiaMore backend returned HTTP \(status)\(code)."
    }
  }
}
