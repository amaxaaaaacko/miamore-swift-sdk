import Foundation

#if canImport(UIKit)
import UIKit
#endif

@MainActor
extension MiaMoreSDK {
  struct AppOpenBody: Codable, Sendable {
    let bundleId: String
    let customerUserId: String
    let openedAt: String
    let tzOffsetMin: Int
  }

  /// Manually track a basic app open event.
  ///
  /// Note: the SDK also auto-tracks this (1 event per ~30 minutes) after `configure()`.
  public static func trackAppOpen() async throws {
    let (cfg, client) = try configuredClient()

    let secondsPerMinute = 60
    let body = AppOpenBody(
      bundleId: cfg.bundleId,
      customerUserId: cfg.customerUserId,
      openedAt: MiaMoreJSON.internetDateTimeFormatter.string(from: Date()),
      tzOffsetMin: TimeZone.current.secondsFromGMT() / secondsPerMinute
    )
    try await client.send(.post("/v1/sdk/appOpen", json: body))
  }
}

// MARK: - Auto tracking

@MainActor
final class MiaMoreAppOpenAutoTracker {
  static let shared = MiaMoreAppOpenAutoTracker()

  private let userDefaults = UserDefaults.standard
  private var started = false

  /// 30 minutes.
  private let minInterval: TimeInterval = 30 * 60

  private init() {}

  func startIfNeeded() {
    guard !started else { return }
    started = true

    #if canImport(UIKit)
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(onDidBecomeActive),
      name: UIApplication.didBecomeActiveNotification,
      object: nil
    )
    #endif

    // fire once on start
    Task { await self.sendIfNeeded() }
  }

  @objc private func onDidBecomeActive() {
    Task { await self.sendIfNeeded() }
  }

  private func key(bundleId: String) -> String {
    "miamore.lastAppOpenSentAt.\(bundleId)"
  }

  private func shouldSend(bundleId: String, now: Date) -> Bool {
    let k = key(bundleId: bundleId)
    let last = userDefaults.double(forKey: k)
    if last <= 0 { return true }
    return now.timeIntervalSince1970 - last >= minInterval
  }

  private func markSent(bundleId: String, now: Date) {
    userDefaults.set(now.timeIntervalSince1970, forKey: key(bundleId: bundleId))
  }

  private func sendIfNeeded() async {
    guard let cfg = MiaMoreSDK.configuration else { return }

    let now = Date()
    guard shouldSend(bundleId: cfg.bundleId, now: now) else { return }

    // Mark before network call to avoid duplicate bursts.
    markSent(bundleId: cfg.bundleId, now: now)

    do {
      try await MiaMoreSDK.trackAppOpen()
    } catch {
      // If it fails, allow retry on next becomeActive by rolling back the timestamp.
      // (This is conservative: we prefer not losing the event.)
      userDefaults.removeObject(forKey: key(bundleId: cfg.bundleId))

      MiaMoreLog.log(.warn, "appOpen tracking failed (\(MiaMoreLog.summary(of: error))); will retry on next activation")
    }
  }
}
