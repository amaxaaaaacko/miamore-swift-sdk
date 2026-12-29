import Foundation

private struct MiaMoreLinkBody: Encodable {
  let bundleId: String
  let customerUserId: String
  let appAccountToken: String
  let environment: MiaMoreEnvironment
  let originalTransactionId: String
}

private struct MiaMoreWebClaimBody: Encodable {
  let bundleId: String
  let customerUserId: String
  let email: String
}

private struct MiaMoreWebClaimResponse: Decodable, Sendable {
  let found: Bool?
}

extension MiaMoreSubscriptionStatus {
  /// What `getSubscriptionStatus()` returns while the customer has no linked purchase yet.
  static func notLinked(environment: MiaMoreEnvironment) -> Self {
    MiaMoreSubscriptionStatus(
      isActive: false,
      expiresAt: nil,
      environment: environment,
      originalTransactionId: "",
      source: nil,
      provider: nil,
      providerAccountId: nil,
      providerChannelId: nil,
      providerCustomerId: nil,
      providerSubscriptionId: nil,
      currentSubscriptionStatus: nil,
      productId: nil,
      priceId: nil,
      entitlementId: nil,
      trialType: nil,
      billingPlanType: nil,
      commitment: nil,
      updatedAt: nil,
      customerEmail: nil
    )
  }
}

extension MiaMoreSDK {
  /// Fetch subscription status from MiaMore backend.
  /// Requires that the user has been linked to Apple `original_transaction_id`.
  public static func getSubscriptionStatus() async throws -> MiaMoreSubscriptionStatus {
    try await requireCore().getSubscriptionStatus()
  }

  /// Link AppsFlyer `customerUserId` to Apple `original_transaction_id`.
  /// Call this once you know `originalTransactionId`.
  public static func link(originalTransactionId: String, environment: MiaMoreEnvironment? = nil) async throws {
    try await requireCore().link(originalTransactionId: originalTransactionId, environment: environment)
  }

  /// Restore a web purchase by the payer's email (lost deep link, reinstall, another device).
  ///
  /// The email is saved on this `customerUserId`'s profile even if nothing matches yet, so a web purchase whose
  /// webhook arrives later still unlocks on the next `getSubscriptionStatus()`. The email is not verified by design.
  /// Throws `SDKError.httpError(status: 400, ...)` with `invalid_email` for a malformed email.
  ///
  /// - Returns: whether any web purchase with this email was found, and the refreshed subscription status.
  public static func claimWebPurchase(email: String) async throws -> MiaMoreWebClaimResult {
    try await requireCore().claimWebPurchase(email: email)
  }
}

extension MiaMoreCore {
  private static let notFoundStatus = 404
  private static let notLinkedCode = "not_linked"

  func getSubscriptionStatus() async throws -> MiaMoreSubscriptionStatus {
    let request = MiaMoreRequest.get("/v1/sdk/subscriptionStatus", query: configuration.identityQuery)
    let response = try await client.response(for: request)
    if response.status == Self.notFoundStatus,
       MiaMoreHTTP.backendErrorCode(in: response.data) == Self.notLinkedCode {
      return .notLinked(environment: configuration.environment)
    }

    try MiaMoreAPIClient.throwIfFailed(status: response.status, data: response.data)
    return try MiaMoreAPIClient.decode(MiaMoreSubscriptionStatus.self, from: response.data)
  }

  func link(originalTransactionId: String, environment: MiaMoreEnvironment? = nil) async throws {
    let body = MiaMoreLinkBody(
      bundleId: configuration.bundleId,
      customerUserId: configuration.customerUserId,
      appAccountToken: configuration.appAccountToken.uuidString,
      environment: environment ?? configuration.environment,
      originalTransactionId: originalTransactionId
    )
    try await client.send(.post("/v1/sdk/link", json: body))
  }

  func claimWebPurchase(email: String) async throws -> MiaMoreWebClaimResult {
    let body = MiaMoreWebClaimBody(
      bundleId: configuration.bundleId,
      customerUserId: configuration.customerUserId,
      email: email
    )
    let claim = try await client.send(.post("/v1/sdk/webClaim", json: body), decoding: MiaMoreWebClaimResponse.self)

    let status = try await getSubscriptionStatus()
    return MiaMoreWebClaimResult(found: claim.found ?? false, status: status)
  }
}
