import Foundation

/// The few values the SDK keeps between launches.
///
/// Apps use `.standard`; tests pass a `UserDefaults` suite of their own. The keys are those of released
/// versions and must not change: a new token key would give every existing user a new `appAccountToken`.
///
/// `@unchecked` because `UserDefaults` is documented as thread-safe but not marked `Sendable`.
struct MiaMoreStorage: @unchecked Sendable {
  static let standard = MiaMoreStorage(defaults: .standard)

  private static let appAccountTokenKey = "com.miamore.sdk.appAccountToken"

  private let defaults: UserDefaults

  init(defaults: UserDefaults) {
    self.defaults = defaults
  }

  func loadOrCreateAppAccountToken() -> UUID {
    if let raw = defaults.string(forKey: Self.appAccountTokenKey), let token = UUID(uuidString: raw) {
      return token
    }
    let token = UUID()
    defaults.set(token.uuidString, forKey: Self.appAccountTokenKey)
    return token
  }

  /// When the last automatic `appOpen` was sent, or `nil` if there is none on record.
  func lastAppOpen(bundleId: String) -> Date? {
    let seconds = defaults.double(forKey: Self.lastAppOpenKey(bundleId))
    return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
  }

  /// Pass `nil` to forget the last event.
  func setLastAppOpen(_ date: Date?, bundleId: String) {
    defaults.set(date?.timeIntervalSince1970, forKey: Self.lastAppOpenKey(bundleId))
  }

  private static func lastAppOpenKey(_ bundleId: String) -> String {
    "miamore.lastAppOpenSentAt.\(bundleId)"
  }
}
