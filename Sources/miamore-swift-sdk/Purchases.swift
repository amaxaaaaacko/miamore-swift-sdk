import Foundation

#if canImport(StoreKit)
import StoreKit

public enum MiaMorePurchaseOutcome: Sendable {
  case success(transactionId: String, originalTransactionId: String, productId: String)
  case pending
  case userCancelled
}

public enum MiaMorePurchaseError: Error {
  case productNotFound
  case failedVerification
  /// The requested billing plan requires StoreKit commitment-plan symbols/runtime support.
  /// SDK v0.1.8+ enables those symbols in the package target; use Xcode 26.5 SDK or newer.
  case unsupportedBillingPlanType
  /// StoreKit returned a purchase result this SDK version does not know. Treat the purchase as not completed.
  case unknownResult
}

extension MiaMorePurchaseError: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .productNotFound:
      return "The App Store product was not found."
    case .failedVerification:
      return "StoreKit could not verify the transaction."
    case .unsupportedBillingPlanType:
      return "This billing plan is not supported by the StoreKit version the app was built with."
    case .unknownResult:
      return "StoreKit returned an unknown purchase result."
    }
  }
}

/// Links the transactions StoreKit delivers outside `purchase()`: renewals, Ask to Buy, purchases on other devices.
///
/// Only the "already started" flag lives on the main actor; the transactions are handled off it.
@MainActor
final class MiaMoreTransactionListener {
  private let currentCore: @Sendable () async -> MiaMoreCore?
  private var updatesTask: Task<Void, Never>?

  init(currentCore: @escaping @Sendable () async -> MiaMoreCore?) {
    self.currentCore = currentCore
  }

  /// Starts, once per process, the `Transaction.updates` listener and a pass over `Transaction.unfinished`.
  ///
  /// The unfinished pass retries transactions whose link failed earlier (see `linkThenFinish`). Both run
  /// at the same time, in no particular order; a transaction seen by both is linked twice, which the backend
  /// already tolerates (`restore()` re-links every entitlement).
  func startIfNeeded() {
    guard updatesTask == nil else { return }

    updatesTask = Task { [currentCore] in await Self.linkAll(in: Transaction.updates, currentCore: currentCore) }
    Task { [currentCore] in await Self.linkAll(in: Transaction.unfinished, currentCore: currentCore) }
  }

  nonisolated private static func linkAll(
    in transactions: Transaction.Transactions,
    currentCore: @Sendable () async -> MiaMoreCore?
  ) async {
    for await result in transactions {
      guard let core = await currentCore() else { continue }
      // Unverified transactions are left untouched.
      guard case .verified(let transaction) = result else {
        core.log.log(.warn, "skipping a transaction StoreKit could not verify")
        continue
      }
      await core.linkThenFinish(originalTransactionId: String(transaction.originalID)) {
        await transaction.finish()
      }
    }
  }
}

extension MiaMoreSDK {
  /// Purchase using StoreKit 2.
  /// - Returns: a simplified outcome (success / pending / cancelled)
  public static func purchase(productId: String) async throws -> MiaMorePurchaseOutcome {
    try await purchase(productId: productId, billingPlanType: nil)
  }

  /// Purchase using StoreKit 2, optionally selecting a billing plan for products that expose multiple plans.
  ///
  /// For monthly subscriptions with a 12-month commitment, pass `.monthlyCommitment`.
  /// The default (`nil` / `.upFront`) keeps the existing StoreKit purchase behavior.
  public static func purchase(productId: String, billingPlanType: BillingPlanType?) async throws -> MiaMorePurchaseOutcome {
    let products = try await Product.products(for: [productId])
    guard let product = products.first else { throw MiaMorePurchaseError.productNotFound }

    let accountToken = try requireCore().configuration.appAccountToken

    let result: Product.PurchaseResult
    switch billingPlanType ?? .upFront {
    case .upFront:
      result = try await product.purchase(options: [.appAccountToken(accountToken)])
    case .monthlyCommitment:
      #if MIAMORE_ENABLE_STOREKIT_COMMITMENT_PLANS
      if #available(iOS 26.4, macOS 26.4, tvOS 26.4, visionOS 26.4, *) {
        result = try await product.purchase(options: [.appAccountToken(accountToken), .billingPlanType(.monthly)])
      } else {
        throw MiaMorePurchaseError.unsupportedBillingPlanType
      }
      #else
      throw MiaMorePurchaseError.unsupportedBillingPlanType
      #endif
    case .unknown:
      throw MiaMorePurchaseError.unsupportedBillingPlanType
    }

    // Read the core again: `configure()` may have set the final customer id while the payment sheet was open, and
    // `getSubscriptionStatus()` will ask about that customer.
    return try await handlePurchaseResult(result, core: try requireCore())
  }

  private static func handlePurchaseResult(
    _ result: Product.PurchaseResult,
    core: MiaMoreCore
  ) async throws -> MiaMorePurchaseOutcome {
    switch result {
    case .success(let verification):
      let transaction = try checkVerified(verification)
      // The purchase succeeded either way; a failed link is retried on the next launch.
      await core.linkThenFinish(originalTransactionId: String(transaction.originalID)) {
        await transaction.finish()
      }

      return .success(
        transactionId: String(transaction.id),
        originalTransactionId: String(transaction.originalID),
        productId: transaction.productID
      )

    case .pending:
      return .pending

    case .userCancelled:
      return .userCancelled

    @unknown default:
      core.log.log(.error, "StoreKit returned an unknown purchase result")
      throw MiaMorePurchaseError.unknownResult
    }
  }

  /// Restore purchases (StoreKit 2).
  /// This triggers App Store sync and returns the set of active entitlements.
  public static func restore() async throws -> [MiaMorePurchaseOutcome] {
    try await AppStore.sync()

    var out: [MiaMorePurchaseOutcome] = []
    for await entitlement in Transaction.currentEntitlements {
      if case .verified(let t) = entitlement {
        out.append(.success(
          transactionId: String(t.id),
          originalTransactionId: String(t.originalID),
          productId: t.productID
        ))

        // Best-effort: the restored entitlement is returned even if linking it fails.
        do {
          try await link(originalTransactionId: String(t.originalID))
        } catch {
          let log = core?.log ?? MiaMoreLog()
          log.log(.warn, "link failed for restored transaction \(t.originalID) (\(MiaMoreLog.summary(of: error)))")
        }
      }
    }

    return out
  }

  private static func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
    switch result {
    case .unverified:
      throw MiaMorePurchaseError.failedVerification
    case .verified(let safe):
      return safe
    }
  }
}
#endif
