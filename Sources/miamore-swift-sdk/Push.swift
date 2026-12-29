import Foundation

#if canImport(UIKit)
import UIKit
#endif

/// Which APNs gateway issued a device token.
///
/// Development-signed builds (Xcode runs, the simulator) get `sandbox` tokens; App Store, TestFlight
/// and Ad Hoc builds get `production` ones. A token only works on its own gateway, so the backend
/// must know which one it is.
public enum MiaMorePushEnvironment: String, Sendable {
  case production
  case sandbox

  /// The environment of the running build, read from its provisioning profile.
  public static var current: MiaMorePushEnvironment {
    #if targetEnvironment(simulator)
    return .sandbox
    #else
    let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
    return fromProvisioningProfile(url.flatMap { try? Data(contentsOf: $0) })
    #endif
  }

  /// `aps-environment` of an `embedded.mobileprovision`. No profile (App Store builds) is production.
  static func fromProvisioningProfile(_ data: Data?) -> MiaMorePushEnvironment {
    guard let data,
          // The profile is a CMS envelope around a plain XML plist; read the plist out of it.
          let text = String(data: data, encoding: .isoLatin1),
          let start = text.range(of: "<?xml"),
          let end = text.range(of: "</plist>", range: start.lowerBound..<text.endIndex),
          let xml = text[start.lowerBound..<end.upperBound].data(using: .isoLatin1),
          let plist = try? PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any],
          let entitlements = plist["Entitlements"] as? [String: Any],
          let aps = entitlements["aps-environment"] as? String
    else { return .production }
    return aps == "development" ? .sandbox : .production
  }
}

@MainActor
extension MiaMoreSDK {
  /// Key of the MiaMore message id in a push payload.
  public static let pushMessageIdKey = "tomasso_message_id"

  /// Register this device's APNs token so MiaMore campaigns can send it pushes.
  ///
  /// Call it from `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)` on every
  /// launch: tokens change, and the backend keeps the latest one per device.
  ///
  /// - Parameters:
  ///   - deviceToken: The token exactly as iOS hands it over.
  ///   - enabled: Pass `false` when the user turned notifications off; the device then gets none.
  ///   - environment: APNs gateway of the token. Default: read from the build's provisioning profile.
  public static func setPushToken(
    _ deviceToken: Data,
    enabled: Bool = true,
    environment: MiaMorePushEnvironment = .current
  ) async throws {
    let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
    try await setPushToken(hex, enabled: enabled, environment: environment)
  }

  /// Same as `setPushToken(_:enabled:environment:)` with the token already as a hex string.
  public static func setPushToken(
    _ token: String,
    enabled: Bool = true,
    environment: MiaMorePushEnvironment = .current
  ) async throws {
    var deviceId: String?
    #if canImport(UIKit) && !os(watchOS)
    deviceId = UIDevice.current.identifierForVendor?.uuidString
    #endif
    try await requireCore().setPushToken(token, enabled: enabled, environment: environment, deviceId: deviceId)
  }

  /// Report that the user opened a MiaMore push, for the campaign's "opened" stats.
  ///
  /// Call it from `userNotificationCenter(_:didReceive:withCompletionHandler:)` with
  /// `response.notification.request.content.userInfo`. Pushes that did not come from MiaMore are
  /// ignored.
  ///
  /// - Returns: `true` when the push was a MiaMore one and the open was recorded.
  @discardableResult
  public static func trackPushOpened(userInfo: [AnyHashable: Any]) async throws -> Bool {
    guard let messageId = userInfo[pushMessageIdKey] as? String, !messageId.isEmpty else {
      return false
    }
    try await trackPushOpened(messageId: messageId)
    return true
  }

  /// Report an opened MiaMore push by its `tomasso_message_id`.
  public static func trackPushOpened(messageId: String) async throws {
    try await requireCore().trackPushOpened(messageId: messageId)
  }
}

private struct MiaMorePushTokenBody: Encodable {
  let bundleId: String
  let customerUserId: String
  let token: String
  let platform = "ios"
  let provider = "apns"
  let environment: String
  let enabled: Bool
  let locale: String
  let appVersion: String?
  let deviceId: String?
}

private struct MiaMorePushOpenedBody: Encodable {
  let bundleId: String
  let messageId: String
}

extension MiaMoreCore {
  func setPushToken(
    _ token: String,
    enabled: Bool,
    environment: MiaMorePushEnvironment,
    deviceId: String?
  ) async throws {
    let body = MiaMorePushTokenBody(
      bundleId: configuration.bundleId,
      customerUserId: configuration.customerUserId,
      token: token,
      environment: environment.rawValue,
      enabled: enabled,
      locale: Locale.current.identifier,
      appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
      deviceId: deviceId
    )
    do {
      try await client.send(.post("/v1/sdk/pushToken", json: body))
    } catch {
      log.log(.warn, "Push token not saved: \(MiaMoreLog.summary(of: error))")
      throw error
    }
  }

  func trackPushOpened(messageId: String) async throws {
    let body = MiaMorePushOpenedBody(bundleId: configuration.bundleId, messageId: messageId)
    do {
      try await client.send(.post("/v1/sdk/pushOpened", json: body))
    } catch {
      log.log(.warn, "Push open not recorded: \(MiaMoreLog.summary(of: error))")
      throw error
    }
  }
}
