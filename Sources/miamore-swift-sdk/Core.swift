import Foundation

/// Everything one `configure()` call sets up: configuration, network client, storage and log.
///
/// An immutable value that is not bound to any actor, so its `async` methods run off the main thread. The public
/// `MiaMoreSDK` methods only pick the current core and call it; tests build a core of their own instead.
struct MiaMoreCore: Sendable {
  let configuration: MiaMoreSDK.Configuration
  let client: MiaMoreAPIClient
  let storage: MiaMoreStorage
  let log: MiaMoreLog

  init(
    configuration: MiaMoreSDK.Configuration,
    storage: MiaMoreStorage = .standard,
    transport: @escaping MiaMoreTransport = MiaMoreAPIClient.urlSessionTransport,
    logSink: MiaMoreLog.Sink? = nil
  ) {
    self.configuration = configuration
    self.client = MiaMoreAPIClient(baseURL: configuration.baseURL, apiKey: configuration.apiKey, transport: transport)
    self.storage = storage
    self.log = MiaMoreLog(threshold: configuration.logLevel, sink: logSink)
  }
}

extension MiaMoreCore {
  func getPaywall(
    placement: String?,
    paywallId: String? = nil,
    experimentId: String? = nil
  ) async throws -> MiaMoreSDK.PaywallResponse {
    let selectors = [
      URLQueryItem(name: "placement", value: placement),
      URLQueryItem(name: "paywallId", value: paywallId),
      URLQueryItem(name: "experimentId", value: experimentId),
    ]
    let query = (configuration.identityQuery + selectors).filter { !($0.value ?? "").isEmpty }
    return try await client.send(.get("/v1/sdk/paywall", query: query), decoding: MiaMoreSDK.PaywallResponse.self)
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
