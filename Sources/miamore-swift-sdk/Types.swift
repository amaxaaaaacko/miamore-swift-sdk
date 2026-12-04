import Foundation

/// A backend string enum that decodes a new or oddly formatted value as `fallback` instead of failing,
/// so one unexpected field never costs the app a whole response.
protocol LenientStringDecodable: RawRepresentable where RawValue == String {
  static var decodableCases: [Self] { get }
  static var fallback: Self { get }
}

extension LenientStringDecodable {
  /// Matches a case's raw value ignoring case and surrounding whitespace.
  init(lenientRawValue raw: String) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    self = Self.decodableCases.first { $0.rawValue.caseInsensitiveCompare(trimmed) == .orderedSame } ?? Self.fallback
  }

  init(lenientFrom decoder: Decoder) throws {
    self.init(lenientRawValue: try decoder.singleValueContainer().decode(String.self))
  }
}

public enum MiaMoreEnvironment: String, Codable, Sendable {
  case prod = "PROD"
  case sandbox = "SANDBOX"
  case unknown = "UNKNOWN"

  public init(from decoder: Decoder) throws {
    try self.init(lenientFrom: decoder)
  }
}

extension MiaMoreEnvironment: LenientStringDecodable {
  static let decodableCases: [Self] = [.prod, .sandbox, .unknown]
  static let fallback: Self = .unknown
}

public enum MiaMoreSubscriptionSource: String, Codable, Sendable {
  case appStore = "app_store"
  case web = "web"
  /// A Google Play entitlement, linked via the Android SDK's own `link()` call.
  case android = "android"
  case unknown = "unknown"

  public init(from decoder: Decoder) throws {
    try self.init(lenientFrom: decoder)
  }
}

extension MiaMoreSubscriptionSource: LenientStringDecodable {
  static let decodableCases: [Self] = [.appStore, .web, .android, .unknown]
  static let fallback: Self = .unknown
}

public enum MiaMorePaymentProvider: String, Codable, Sendable {
  case stripe
  case solidgate
  case paddle
  case unknown

  public init(from decoder: Decoder) throws {
    try self.init(lenientFrom: decoder)
  }
}

extension MiaMorePaymentProvider: LenientStringDecodable {
  static let decodableCases: [Self] = [.stripe, .solidgate, .paddle, .unknown]
  static let fallback: Self = .unknown
}

public enum MiaMoreLogLevel: String, Codable, Sendable {
  case debug
  case info
  case warn
  case error
  case none
}

public struct MiaMoreSubscriptionStatus: Codable, Sendable {
  public struct Commitment: Codable, Sendable {
    public let expirationDate: Date?
    public let billingPeriodNumber: Int?
    public let totalBillingPeriods: Int?
    public let totalPrice: String?
    public let autoRenewStatus: String?

    enum CodingKeys: String, CodingKey {
      case expirationDate = "expiration_date"
      case billingPeriodNumber = "billing_period_number"
      case totalBillingPeriods = "total_billing_periods"
      case totalPrice = "total_price"
      case autoRenewStatus = "auto_renew_status"
    }
  }

  public let isActive: Bool
  public let expiresAt: Date?
  public let environment: MiaMoreEnvironment
  /// Present for App Store subscriptions. Empty for web-only subscriptions on older backend responses.
  public let originalTransactionId: String
  /// Entitlement source selected by backend. `nil` means older backend response.
  public let source: MiaMoreSubscriptionSource?
  /// Web payment provider when `source == .web`.
  public let provider: MiaMorePaymentProvider?
  public let providerAccountId: String?
  public let providerChannelId: String?
  public let providerCustomerId: String?
  public let providerSubscriptionId: String?
  public let currentSubscriptionStatus: String?
  public let productId: String?
  public let priceId: String?
  public let entitlementId: String?
  public let trialType: String?
  public let billingPlanType: MiaMoreSDK.BillingPlanType?
  public let commitment: Commitment?
  public let updatedAt: Date?
  /// Payer email: from the web purchase (Stripe/Solidgate/Paddle), else the email the user restored a purchase with.
  /// `nil` when unknown or on older backend responses.
  public let customerEmail: String?

  enum CodingKeys: String, CodingKey {
    case isActive = "is_active"
    case expiresAt = "expires_at"
    case environment
    case originalTransactionId = "original_transaction_id"
    case source
    case provider
    case providerAccountId = "provider_account_id"
    case providerChannelId = "provider_channel_id"
    case providerCustomerId = "provider_customer_id"
    case providerSubscriptionId = "provider_subscription_id"
    case currentSubscriptionStatus = "current_subscription_status"
    case productId = "product_id"
    case priceId = "price_id"
    case entitlementId = "entitlement_id"
    case trialType = "trial_type"
    case billingPlanType = "billing_plan_type"
    case commitment
    case updatedAt = "updated_at"
    case customerEmail = "customer_email"
  }
}

// Declared in an extension so the memberwise initializer stays available.
extension MiaMoreSubscriptionStatus {
  /// Only `is_active` is required: a missing or `null` `environment` becomes `.unknown` and a missing
  /// `original_transaction_id` becomes `""`, so older or newer backends still unlock the app.
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      isActive: try container.decode(Bool.self, forKey: .isActive),
      expiresAt: try container.decodeIfPresent(Date.self, forKey: .expiresAt),
      environment: try container.decodeIfPresent(MiaMoreEnvironment.self, forKey: .environment) ?? .unknown,
      originalTransactionId: try container.decodeIfPresent(String.self, forKey: .originalTransactionId) ?? "",
      source: try container.decodeIfPresent(MiaMoreSubscriptionSource.self, forKey: .source),
      provider: try container.decodeIfPresent(MiaMorePaymentProvider.self, forKey: .provider),
      providerAccountId: try container.decodeIfPresent(String.self, forKey: .providerAccountId),
      providerChannelId: try container.decodeIfPresent(String.self, forKey: .providerChannelId),
      providerCustomerId: try container.decodeIfPresent(String.self, forKey: .providerCustomerId),
      providerSubscriptionId: try container.decodeIfPresent(String.self, forKey: .providerSubscriptionId),
      currentSubscriptionStatus: try container.decodeIfPresent(String.self, forKey: .currentSubscriptionStatus),
      productId: try container.decodeIfPresent(String.self, forKey: .productId),
      priceId: try container.decodeIfPresent(String.self, forKey: .priceId),
      entitlementId: try container.decodeIfPresent(String.self, forKey: .entitlementId),
      trialType: try container.decodeIfPresent(String.self, forKey: .trialType),
      billingPlanType: try container.decodeIfPresent(MiaMoreSDK.BillingPlanType.self, forKey: .billingPlanType),
      commitment: try container.decodeIfPresent(Commitment.self, forKey: .commitment),
      updatedAt: try container.decodeIfPresent(Date.self, forKey: .updatedAt),
      customerEmail: try container.decodeIfPresent(String.self, forKey: .customerEmail)
    )
  }
}

/// Result of `MiaMoreSDK.claimWebPurchase(email:)`.
public struct MiaMoreWebClaimResult: Sendable {
  /// Whether any web purchase with this email exists for the app (active or not).
  public let found: Bool
  /// Subscription status fetched right after the claim. Unlock from `status.isActive`.
  public let status: MiaMoreSubscriptionStatus
}

public struct MiaMoreAttributionPayload: @unchecked Sendable {
  public let raw: [String: Any]

  public init(raw: [String: Any]) {
    self.raw = raw
  }

  public func toJSONData() throws -> Data {
    try JSONSerialization.data(withJSONObject: raw, options: [])
  }
}
