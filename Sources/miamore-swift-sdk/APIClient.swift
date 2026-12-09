import Foundation

/// One backend call: method, path under the base URL, query and an optional JSON body.
struct MiaMoreRequest: Sendable {
  enum Method: String, Sendable {
    case get = "GET"
    case post = "POST"
  }

  let method: Method
  let path: String
  let query: [URLQueryItem]
  let body: Data?

  static func get(_ path: String, query: [URLQueryItem] = []) -> Self {
    Self(method: .get, path: path, query: query, body: nil)
  }

  static func post(_ path: String, json body: some Encodable) throws -> Self {
    Self(method: .post, path: path, query: [], body: try MiaMoreJSON.encoder().encode(body))
  }

  /// For bodies with free-form parts that `Codable` cannot describe, such as the AppsFlyer attribution payload.
  ///
  /// Throws `EncodingError.invalidValue` for an object JSON cannot represent (e.g. one holding a `Date`):
  /// `JSONSerialization` would raise an Objective-C exception and crash the app instead.
  static func post(_ path: String, jsonObject: [String: Any]) throws -> Self {
    guard JSONSerialization.isValidJSONObject(jsonObject) else {
      let context = EncodingError.Context(codingPath: [], debugDescription: "Request body is not a valid JSON object")
      throw EncodingError.invalidValue(jsonObject, context)
    }
    return Self(method: .post, path: path, query: [], body: try JSONSerialization.data(withJSONObject: jsonObject))
  }
}

/// Sends `MiaMoreRequest`s to the MiaMore backend: auth and JSON headers, timeout, status check, decoding.
struct MiaMoreAPIClient: Sendable {
  static let timeout: TimeInterval = 30

  private static let jsonContentType = "application/json"
  private static let firstFailureStatus = 300

  let baseURL: URL
  let apiKey: String
  let session: URLSession

  init(baseURL: URL, apiKey: String, session: URLSession = .shared) {
    self.baseURL = baseURL
    self.apiKey = apiKey
    self.session = session
  }

  init(configuration: MiaMoreSDK.Configuration, session: URLSession = .shared) {
    self.init(baseURL: configuration.baseURL, apiKey: configuration.apiKey, session: session)
  }

  /// Sends the request and returns the body and status, whatever the status.
  ///
  /// Throws only when no HTTP response arrives (`URLError`, `SDKError.invalidResponse`) or the URL is invalid.
  func response(for request: MiaMoreRequest) async throws -> (data: Data, status: Int) {
    let (data, response) = try await session.data(for: try urlRequest(for: request))
    guard let http = response as? HTTPURLResponse else { throw MiaMoreSDK.SDKError.invalidResponse }
    return (data, http.statusCode)
  }

  /// Sends the request and throws `SDKError.httpError` for a non-2xx status.
  @discardableResult
  func send(_ request: MiaMoreRequest) async throws -> Data {
    let (data, status) = try await response(for: request)
    try Self.throwIfFailed(status: status, data: data)
    return data
  }

  func send<Response: Decodable & Sendable>(
    _ request: MiaMoreRequest,
    decoding type: Response.Type
  ) async throws -> Response {
    try Self.decode(type, from: try await send(request))
  }

  static func throwIfFailed(status: Int, data: Data) throws {
    guard status >= firstFailureStatus else { return }
    throw MiaMoreSDK.SDKError.httpError(status: status, body: String(data: data, encoding: .utf8))
  }

  static func decode<Response: Decodable>(_ type: Response.Type, from data: Data) throws -> Response {
    try MiaMoreJSON.decoder().decode(type, from: data)
  }

  private func urlRequest(for request: MiaMoreRequest) throws -> URLRequest {
    let url = try MiaMoreHTTP.buildURL(baseURL: baseURL, path: request.path, query: request.query)
    var urlRequest = URLRequest(url: url, timeoutInterval: Self.timeout)
    urlRequest.httpMethod = request.method.rawValue
    urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    urlRequest.setValue(Self.jsonContentType, forHTTPHeaderField: "Accept")
    if let body = request.body {
      urlRequest.setValue(Self.jsonContentType, forHTTPHeaderField: "Content-Type")
      urlRequest.httpBody = body
    }
    return urlRequest
  }
}

extension MiaMoreSDK {
  /// The current configuration and a client for it, or `SDKError.notConfigured`.
  static func configuredClient() throws -> (configuration: Configuration, client: MiaMoreAPIClient) {
    guard let configuration = configuration else { throw SDKError.notConfigured }
    return (configuration, MiaMoreAPIClient(configuration: configuration))
  }
}

extension MiaMoreSDK.Configuration {
  /// `bundleId` and `customerUserId`, which identify the caller in GET requests.
  var identityQuery: [URLQueryItem] {
    [
      URLQueryItem(name: "bundleId", value: bundleId),
      URLQueryItem(name: "customerUserId", value: customerUserId),
    ]
  }
}
