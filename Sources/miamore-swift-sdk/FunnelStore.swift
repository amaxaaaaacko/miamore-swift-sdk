#if canImport(StoreKit) && canImport(WebKit)
import Foundation
import StoreKit

/// A store product a funnel plan is sold as.
struct FunnelProduct: Decodable, Sendable, Equatable {
  let planId: String
  let productId: String
}

enum FunnelPurchaseStatus: String, Sendable {
  case purchased, cancelled, pending
}

/// What a funnel needs from the store. Tests replace it.
@MainActor
protocol FunnelStore {
  /// Products by plan id, as the funnel page reads them. What the store does not sell is left out.
  func products(_ items: [FunnelProduct]) async throws -> [String: [String: Any]]
  func purchase(_ item: FunnelProduct) async throws -> FunnelPurchaseStatus
  /// Whether there was something to restore.
  func restore() async throws -> Bool
}

/// StoreKit 2 through the SDK's own purchase calls, so purchases are linked as usual.
struct StoreKitFunnelStore: FunnelStore {
  func products(_ items: [FunnelProduct]) async throws -> [String: [String: Any]] {
    let found = try await Product.products(for: Set(items.map(\.productId)))
    let byId = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var out: [String: [String: Any]] = [:]
    for item in items {
      guard let product = byId[item.productId] else { continue }
      out[item.planId] = await Self.describe(product)
    }
    return out
  }

  func purchase(_ item: FunnelProduct) async throws -> FunnelPurchaseStatus {
    switch try await MiaMoreSDK.purchase(productId: item.productId) {
    case .success: .purchased
    case .userCancelled: .cancelled
    case .pending: .pending
    }
  }

  func restore() async throws -> Bool {
    do {
      return try await !MiaMoreSDK.restore().isEmpty
    } catch StoreKitError.userCancelled {
      return false
    }
  }

  private static func describe(_ product: Product) async -> [String: Any] {
    var out: [String: Any] = [
      "displayPrice": product.displayPrice,
      "price": NSDecimalNumber(decimal: product.price).doubleValue,
      "currency": product.priceFormatStyle.currencyCode,
    ]
    guard let subscription = product.subscription else { return out }
    if let period = describe(subscription.subscriptionPeriod) { out["period"] = period }

    // Promised on screen, so only to those who can still have it.
    if let offer = subscription.introductoryOffer,
      let kind = kind(of: offer.paymentMode),
      let period = describe(offer.period),
      await subscription.isEligibleForIntroOffer
    {
      out["intro"] = [
        "kind": kind,
        "period": period,
        "displayPrice": offer.displayPrice,
        "cycles": offer.periodCount,
      ] as [String: Any]
    }
    return out
  }

  private static func describe(_ period: Product.SubscriptionPeriod) -> [String: Any]? {
    let unit: String
    switch period.unit {
    case .day: unit = "day"
    case .week: unit = "week"
    case .month: unit = "month"
    case .year: unit = "year"
    @unknown default: return nil
    }
    return ["unit": unit, "value": period.value]
  }

  private static func kind(of mode: Product.SubscriptionOffer.PaymentMode) -> String? {
    switch mode {
    case .freeTrial: "free_trial"
    case .payAsYouGo: "pay_as_you_go"
    case .payUpFront: "pay_up_front"
    default: nil
    }
  }
}

/// Random-looking id of this install for funnel statistics and A/B tests. The React Native SDK makes
/// the same one, so the two must not drift apart (both have a test with the same id).
func funnelVisitor(of accountToken: UUID) -> String {
  let text = Array(accountToken.uuidString.lowercased().utf16)
  let hex = (0..<4).map { part -> String in
    // FNV-1a with a different start for each part, then a final mix.
    var h: UInt32 = 0x811c_9dc5 ^ (UInt32(part + 1) &* 0x9e37_79b1)
    for unit in text { h = (h ^ UInt32(unit)) &* 0x0100_0193 }
    h = (h ^ (h >> 16)) &* 0x85eb_ca6b
    h = (h ^ (h >> 13)) &* 0xc2b2_ae35
    return String(format: "%08x", h ^ (h >> 16))
  }.joined()
  let digits = Array(hex)
  func part(_ range: Range<Int>) -> String { String(digits[range]) }
  return [part(0..<8), part(8..<12), "4" + part(13..<16), "8" + part(17..<20), part(20..<32)]
    .joined(separator: "-")
}
#endif
