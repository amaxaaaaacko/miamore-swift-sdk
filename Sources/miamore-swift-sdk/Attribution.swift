import Foundation

extension MiaMoreSDK {
  /// Store AppsFlyer id (if you want it separately from customerUserId).
  public static func setIntegrationIdentifier(appsflyerId: String) async throws {
    try await updateAttribution(appsflyerId: appsflyerId, firebaseAppInstanceId: nil, payload: nil)
  }

  /// Store Firebase Analytics App Instance ID for Firebase / Google Analytics server-side events.
  ///
  /// Call this once on every app launch after Firebase has been configured and MiaMoreSDK.configure() has run.
  /// The app should obtain the value from Firebase Analytics, e.g. `Analytics.appInstanceID()`.
  public static func setIntegrationIdentifier(firebaseAppInstanceId: String) async throws {
    try await updateAttribution(appsflyerId: nil, firebaseAppInstanceId: firebaseAppInstanceId, payload: nil)
  }

  /// Send attribution payload to MiaMore backend.
  public static func updateAttribution(
    appsflyerId: String? = nil,
    firebaseAppInstanceId: String? = nil,
    payload: MiaMoreAttributionPayload?
  ) async throws {
    let core = try requireCore()
    let request = try core.attributionRequest(
      appsflyerId: appsflyerId,
      firebaseAppInstanceId: firebaseAppInstanceId,
      payload: payload
    )
    try await core.client.send(request)
  }
}

extension MiaMoreCore {
  /// Synchronous on purpose: the payload may hold mutable objects such as `NSMutableDictionary`, so it is turned
  /// into JSON before the caller gets a chance to change them. Doing it off the main actor could crash the app.
  func attributionRequest(
    appsflyerId: String? = nil,
    firebaseAppInstanceId: String? = nil,
    payload: MiaMoreAttributionPayload?
  ) throws -> MiaMoreRequest {
    var body: [String: Any] = [
      "bundleId": configuration.bundleId,
      "customerUserId": configuration.customerUserId,
    ]
    if let appsflyerId {
      body["appsflyerId"] = appsflyerId
    }
    if let firebaseAppInstanceId {
      body["firebaseAppInstanceId"] = firebaseAppInstanceId
    }
    if let payload {
      body["payload"] = payload.raw
    }

    // The payload is free-form AppsFlyer data, so this body is built as a JSON object rather than `Codable`.
    return try .post("/v1/sdk/attribution", jsonObject: body)
  }
}
