import Foundation

#if canImport(UIKit)
import UIKit
#endif

private struct MiaMoreAppOpenBody: Encodable {
  let bundleId: String
  let customerUserId: String
  let openedAt: String
  let tzOffsetMin: Int
}

extension MiaMoreSDK {
  /// Manually track a basic app open event.
  ///
  /// Note: the SDK also auto-tracks this (1 event per ~30 minutes) after `configure()`.
  public static func trackAppOpen() async throws {
    try await requireCore().trackAppOpen()
  }
}

extension MiaMoreCore {
  func trackAppOpen() async throws {
    let secondsPerMinute = 60
    let body = MiaMoreAppOpenBody(
      bundleId: configuration.bundleId,
      customerUserId: configuration.customerUserId,
      openedAt: MiaMoreJSON.internetDateTimeFormatter.string(from: Date()),
      tzOffsetMin: TimeZone.current.secondsFromGMT() / secondsPerMinute
    )
    try await client.send(.post("/v1/sdk/appOpen", json: body))
  }
}

// MARK: - Auto tracking

/// Sends `appOpen` on start and whenever the app becomes active, at most once per `minInterval`.
///
/// Stays on the main actor: UIKit posts the activation there, and it keeps two activations from both passing
/// the interval check.
@MainActor
final class MiaMoreAppOpenAutoTracker {
  /// 30 minutes.
  private static let minInterval: TimeInterval = 30 * 60

  private let currentCore: () -> MiaMoreCore?
  private var started = false

  init(currentCore: @escaping () -> MiaMoreCore?) {
    self.currentCore = currentCore
  }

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

  func sendIfNeeded(now: Date = Date()) async {
    guard let core = currentCore() else { return }

    let bundleId = core.configuration.bundleId
    if let last = core.storage.lastAppOpen(bundleId: bundleId), now.timeIntervalSince(last) < Self.minInterval {
      return
    }

    // Mark before network call to avoid duplicate bursts.
    core.storage.setLastAppOpen(now, bundleId: bundleId)

    do {
      try await core.trackAppOpen()
    } catch {
      // If it fails, allow retry on next becomeActive by rolling back the timestamp.
      // (This is conservative: we prefer not losing the event.)
      core.storage.setLastAppOpen(nil, bundleId: bundleId)

      core.log.log(.warn, "appOpen tracking failed (\(MiaMoreLog.summary(of: error))); will retry on next activation")
    }
  }
}
