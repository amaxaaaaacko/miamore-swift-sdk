import Foundation

enum MiaMoreHTTP {
  static func buildURL(baseURL: URL, path: String, query: [URLQueryItem]) throws -> URL {
    var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
    if comps == nil {
      comps = URLComponents(string: baseURL.absoluteString)
    }
    guard var c = comps else { throw MiaMoreSDK.SDKError.invalidBaseURL }

    let basePath = c.path
    let normalized = basePath.hasSuffix("/") ? String(basePath.dropLast()) : basePath
    c.path = normalized + path
    // An empty array would still leave a trailing `?`.
    c.queryItems = query.isEmpty ? nil : query

    guard let url = c.url else { throw MiaMoreSDK.SDKError.invalidBaseURL }
    return url
  }
}

private struct MiaMoreBackendErrorBody: Decodable {
  let error: String?
}

extension MiaMoreHTTP {
  /// The `error` string of a backend JSON error body such as `{"error":"not_linked"}`, if there is one.
  static func backendErrorCode(in body: Data) -> String? {
    (try? JSONDecoder().decode(MiaMoreBackendErrorBody.self, from: body))?.error
  }
}

/// JSON coding shared by every request and response.
enum MiaMoreJSON {
  // `ISO8601DateFormatter` is thread-safe; these are configured once and never mutated afterwards.
  nonisolated(unsafe) private static let fractionalSecondsFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()

  /// `2026-01-02T03:04:05Z`, the format the SDK sends dates in.
  nonisolated(unsafe) static let internetDateTimeFormatter = ISO8601DateFormatter()

  static func encoder() -> JSONEncoder {
    JSONEncoder()
  }

  /// Decodes dates from ISO 8601 strings, with or without fractional seconds.
  static func decoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom(decodeISODate)
    return decoder
  }

  static func date(fromISO string: String) -> Date? {
    fractionalSecondsFormatter.date(from: string) ?? internetDateTimeFormatter.date(from: string)
  }

  private static func decodeISODate(_ decoder: Decoder) throws -> Date {
    let container = try decoder.singleValueContainer()
    let string = try container.decode(String.self)
    guard let date = date(fromISO: string) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO date: \(string)")
    }
    return date
  }
}
