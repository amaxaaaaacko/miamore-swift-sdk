# MiaMore Swift SDK

Internal Swift/iOS SDK. It fetches **paywalls + products**, supports **purchases/restore** (StoreKit 2), and fetches **subscription status** from your backend.

## Documentation

- [Quick start](#installation)
- [Paywalls / Products](#paywalls--products)
- [Purchases](#purchases)
- [Profile / Subscription Status](#profile--subscription-status)
- [Firebase / Google Analytics](#firebase--google-analytics)
- [Monthly subscriptions with a 12-month commitment](docs/monthly-commitment-subscriptions.md)
- [Web payments](docs/web-payments.md)

> The SDK is **one library** shared across projects. You do **not** hardcode bundle ids per build. Each app uses its own `bundleId` and `apiKey` configured in AdminJS.

---

## Installation

### Swift Package Manager (recommended)

**Xcode:**
- *File → Add Packages…*
- URL: `https://github.com/amaxaaaaacko/miamore-swift-sdk`
- Version: `from 0.1.18`

**Package.swift:**

```swift
.package(url: "https://github.com/amaxaaaaacko/miamore-swift-sdk", from: "0.1.18"),
```

**Module / target name**
- Target: `miamore-swift-sdk`
- Module: `miamore_swift_sdk`

```swift
import miamore_swift_sdk
```

### CocoaPods

Not supported yet.

If you want this, we can ship a `podspec` that wraps the SwiftPM package.

### XCFramework

Not supported yet.

If you want this, we can add a GitHub Action to build and attach an XCFramework to Releases.

---

## Initialization

Call once at app launch (e.g. `AppDelegate` / `@main`):

```swift
import Foundation
import miamore_swift_sdk

let baseURL = URL(string: "https://<your-sdk-service>")!

await MainActor.run {
  MiaMoreSDK.configure(
    baseURL: baseURL,
    bundleId: Bundle.main.bundleIdentifier!,
    apiKey: "<sdk_api_key from AdminJS>",
    customerUserId: appsFlyerCustomerUserId,
    environment: .prod,
    logLevel: .info
  )
}
```

### Required parameters
- `baseURL` – your SDK service base URL
- `bundleId` – app bundle id (must match `apps/{bundleId}`)
- `apiKey` – per-app SDK API key (generated in AdminJS). **Do not hard-code or commit it.**
- `customerUserId` – AppsFlyer-generated id (passed from app)

### Environment (PROD/SANDBOX)
Currently inferred server-side.
If you need explicit env switching in the SDK, we will add an optional `environment` parameter.

### Log level
`logLevel` (default `.info`) filters what the SDK writes to the unified log (Console.app / Xcode, subsystem `com.miamore.sdk`).
Failures the SDK recovers from on its own, such as a `link` that will be retried or a failed `appOpen`, are logged as `warn`; use `.none` to silence the SDK.
Log messages never include customer ids, emails or response bodies.

---

## Paywalls / Products

### Get paywall by placement (recommended)

```swift
let res = try await MiaMoreSDK.getPaywall(placement: "main")
let paywall = res.paywall

for p in paywall.products {
  print(p.productId)
  print(p.billingPlanType?.rawValue ?? "default")
}
```

### Get paywall by id / experiment id

```swift
let res = try await MiaMoreSDK.getPaywall(
  placement: nil,
  paywallId: "main_paywall_v1",
  experimentId: nil
)
```

### Get products for a paywall

The SDK returns `paywall.products` as an ordered list of product identifiers.
Use StoreKit to fetch `Product` objects.

For a yearly App Store product that has both normal annual billing and monthly billing with a 12-month commitment, AdminJS/backend can return the same `product_id` more than once with different `billing_plan_type` values:

```json
[
  { "product_id": "com.example.pro.yearly", "billing_plan_type": "up_front", "sort": 1 },
  { "product_id": "com.example.pro.yearly", "billing_plan_type": "monthly", "sort": 2 }
]
```

Supported billing plan values in the SDK:
- `.upFront` / JSON `"up_front"` — standard up-front billing
- `.monthlyCommitment` / JSON `"monthly"` — monthly billing with a 12-month commitment

---

## Purchases

StoreKit 2 APIs:
- `purchase(productId:)`
- `purchase(productId:billingPlanType:)`
- `restore()`

The SDK starts a single StoreKit `Transaction.updates` listener from `configure()` so delayed/asynchronous successful purchases can still be linked and finished. Apps should call `configure()` once at launch before opening paywalls.

A transaction is finished only after it has been linked. If linking fails for a reason a retry can fix (offline, timeout, 5xx), the SDK leaves the transaction unfinished and links it again on the next `configure()`; `purchase()` still returns `.success`.

Standard purchase:

```swift
let outcome = try await MiaMoreSDK.purchase(productId: "com.example.pro.yearly")
```

Monthly billing with a 12-month commitment:

```swift
let outcome = try await MiaMoreSDK.purchase(
  productId: "com.example.pro.yearly",
  billingPlanType: .monthlyCommitment
)
```

This uses Apple StoreKit's `Product.PurchaseOption.billingPlanType(.monthly)`.
Starting with SDK `v0.1.8`, the package manifest enables `MIAMORE_ENABLE_STOREKIT_COMMITMENT_PLANS` automatically when the installed Apple SDK exposes StoreKit's billing-plan purchase option. Apps do not need to add that active compilation condition manually; app-target flags do not affect Swift Package targets.

Because the StoreKit billing-plan symbol requires Xcode 26.5 SDK or newer, older Apple SDKs keep compiling the package without the commitment purchase path; in that case requesting `.monthlyCommitment` still throws `MiaMorePurchaseError.unsupportedBillingPlanType`. Existing apps pinned to older SDK tags are not affected by this release.

Normal `.upFront` purchases keep the existing StoreKit purchase behavior.

---

## Funnels

Onboarding and paywalls made in the Grandioso Mafioso admin. Screens, texts, App Store products and
A/B tests change there without an app release. Call `configure()` first, then show the view:

```swift
MiaMoreFunnelView(
  url: URL(string: "<address from the funnel's «Подключение» tab>")!,
  code: "<funnel code>",
  onClose: { result in close(result.purchased) }
) {
  YourPaywallView()
}
```

From UIKit, wrap it in `UIHostingController(rootView:)`.

- The last closure is the app's own paywall. It is shown when the page or any App Store price did not
  load within `timeout` (8 seconds by default), so the user never sees wrong prices or an empty screen.
  `onUnavailable` tells why.
- `result.purchased` says whether anything was bought or restored. Do not judge by `result.reason`:
  closing an extra offer after a purchase is `dismissed`.
- Purchases go through `MiaMoreSDK.purchase`, so they are linked and finished as usual.
- `onEvent` gets every step for the app's own analytics. The funnel already sends the Mixpanel events
  set in the admin, under the configured `customerUserId`.
- `requestPush` asks for push permission when a funnel screen offers it.
- The funnel opens only with the `apiKey` of the application it belongs to. Otherwise `fallback` is shown
  and `onUnavailable` gets `http_401`.

---

## Profile / Subscription Status

### Fetch subscription status from our backend (fast)

This is designed to be independent from Adapty.

Server endpoint: `GET /v1/sdk/subscriptionStatus`.

> Requires that the user is linked to Apple `original_transaction_id`.

SDK method:
- `getSubscriptionStatus()` → returns `expiresAt`, `isActive`, `source`, `provider`, `currentSubscriptionStatus`, `billingPlanType`, optional `commitment` details, web payment fields when entitlement comes from Stripe/Solidgate/Paddle, and `customerEmail` (the payer email, or the email the user restored a purchase with; `nil` when unknown).
  Only `is_active` is required: an unknown `environment` / `source` / `provider` value decodes as `.unknown`, a missing `environment` as `.unknown` and a missing `original_transaction_id` as `""`, so a backend change never fails the whole status.

**Current backend logic:** `isActive = expires_at > now`, except terminal/problem statuses such as billing retry, refund, or expiration are treated as inactive.

### Linking user to Apple original_transaction_id

To resolve subscription status by `customer_user_id`, the backend needs mapping:
`customer_user_id → original_transaction_id`.

Server endpoint: `POST /v1/sdk/link`.

SDK helper method: `link(originalTransactionId:environment:)`.

### Restoring a web purchase by email

A web-funnel buyer normally unlocks through the deep link that carries the provider customer id (`ctm_…`, `cus_…`)
used as `customerUserId`. If the deep link is lost (reinstall, another device), ask for the email they paid with:

```swift
let result = try await MiaMoreSDK.claimWebPurchase(email: email)
if result.status.isActive {
  // unlock premium
} else if !result.found {
  // "No purchase found for this email"
}
```

Server endpoint: `POST /v1/sdk/webClaim`. The email is saved on the profile even when nothing matches yet, so a purchase
whose webhook arrives later unlocks on the next `getSubscriptionStatus()`. It is not verified by design (one email may
be used on several devices). A malformed email throws `SDKError.httpError(status: 400, body: …invalid_email…)`.

---

## Attribution

Use attribution helpers to send third-party installation identifiers to the backend.

### AppsFlyer

```swift
try await MiaMoreSDK.setIntegrationIdentifier(appsflyerId: appsFlyerCustomerUserId)
```

### Firebase / Google Analytics

If the app uses Firebase Analytics, send the Firebase App Instance ID once on every app launch after:

1. `FirebaseApp.configure()`
2. `MiaMoreSDK.configure(...)`

Do this before any purchase flow, otherwise server-side subscription events cannot be attached to the Firebase installation.

```swift
import FirebaseCore
import FirebaseAnalytics
import miamore_swift_sdk

FirebaseApp.configure()

await MainActor.run {
  MiaMoreSDK.configure(
    baseURL: URL(string: "https://<your-sdk-service>")!,
    bundleId: Bundle.main.bundleIdentifier!,
    apiKey: "<sdk_api_key>",
    customerUserId: appsFlyerCustomerUserId
  )
}

if let firebaseAppInstanceId = Analytics.appInstanceID() {
  try await MiaMoreSDK.setIntegrationIdentifier(firebaseAppInstanceId: firebaseAppInstanceId)
}
```

The SDK intentionally does not depend on Firebase. The host app owns Firebase setup and passes the resulting App Instance ID into MiaMore.

- `setIntegrationIdentifier(appsflyerId:)`
- `setIntegrationIdentifier(firebaseAppInstanceId:)`
- `updateAttribution(appsflyerId:firebaseAppInstanceId:payload:)`

---

## Push notifications

MiaMore campaigns can send pushes to your users. The app owns the notification permission prompt and
`UNUserNotificationCenter`; the SDK only tells the backend where to send pushes and which ones were opened.

The app also needs the **Push Notifications** capability, and the APNs key (`.p8`) set on the app's iOS
platform in the MiaMore admin.

### Send the device token

Call it on every launch, right after iOS hands over the token:

```swift
func application(_ application: UIApplication,
                 didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
  Task { try? await MiaMoreSDK.setPushToken(deviceToken) }
}
```

The SDK tells the backend whether the token is a sandbox one (Xcode builds) or a production one
(TestFlight / App Store), reading the build's provisioning profile; pass `environment:` to override.
When the user has turned notifications off, send `enabled: false` so the device gets no pushes:

```swift
let settings = await UNUserNotificationCenter.current().notificationSettings()
try await MiaMoreSDK.setPushToken(deviceToken, enabled: settings.authorizationStatus == .authorized)
```

### Report opened pushes

```swift
func userNotificationCenter(_ center: UNUserNotificationCenter,
                            didReceive response: UNNotificationResponse) async {
  let userInfo = response.notification.request.content.userInfo
  _ = try? await MiaMoreSDK.trackPushOpened(userInfo: userInfo)
  // Optional: MiaMore pushes may carry a "deeplink" string in userInfo.
}
```

Pushes from other senders are ignored (the method returns `false`).

- `setPushToken(_ deviceToken: Data, enabled:environment:)`
- `setPushToken(_ token: String, enabled:environment:)`
- `trackPushOpened(userInfo:)` / `trackPushOpened(messageId:)`

---

### Pictures in pushes (optional)

A push can carry a picture (set in Tomasso). iOS shows it only through a
Notification Service Extension in your app; without one, pushes still arrive,
just without the picture.

1. In Xcode: File → New → Target → **Notification Service Extension**.
2. Add the `MiaMoreNotificationService` library of this package to that target
   (not the main `miamore-swift-sdk` one).
3. Replace the generated `NotificationService.swift` with:

```swift
import MiaMoreNotificationService

final class NotificationService: MiaMoreNotificationService {}
```

That is all. The extension downloads `image_url` and attaches it. If the push has
no picture, the link is dead or the download runs out of time, the push is shown
as it came, so nothing is ever lost or delayed. Pictures must be https; JPG or
PNG, ideally 2:1 and under 1 MB (the Android limit).

Android needs no code: FCM shows the picture itself.

## Callbacks / Errors

The SDK uses `async/await`.

Errors are thrown as `MiaMoreSDK.SDKError`:
- `notConfigured`
- `invalidBaseURL`
- `invalidResponse`
- `httpError(status:body:)`

`SDKError` is a `LocalizedError` (`localizedDescription` is readable), and `error.backendCode` gives the backend's
error code without parsing the body:

```swift
do {
  _ = try await MiaMoreSDK.claimWebPurchase(email: email)
} catch let error as MiaMoreSDK.SDKError where error.backendCode == "invalid_email" {
  showInvalidEmail()
}
```

Purchases throw `MiaMorePurchaseError`: `productNotFound`, `failedVerification`, `unsupportedBillingPlanType`, and
`unknownResult` when StoreKit returns a result this SDK version does not know (treat the purchase as not completed).

---

## Threads / Concurrency

`MiaMoreSDK` is `@MainActor` (configuration is UI-safe).
Network calls are `async` and safe to call from any context: building requests, waiting for the backend and decoding
responses happen off the main thread, as does linking the transactions StoreKit delivers in the background.

---

## Info.plist / Capabilities

None required by this SDK.

(Your app will still need StoreKit entitlements / capabilities if you implement purchases.)

---

## Code Examples

### Full example

```swift
import Foundation
import miamore_swift_sdk

@MainActor
func boot(customerUserId: String) async {
  MiaMoreSDK.configure(
    baseURL: URL(string: "https://<your-sdk-service>")!,
    bundleId: Bundle.main.bundleIdentifier!,
    apiKey: "<sdk_api_key>",
    customerUserId: customerUserId
  )

  do {
    let res = try await MiaMoreSDK.getPaywall(placement: "main")
    print("Paywall:", res.paywall.paywallId)
  } catch {
    print("SDK error:", error)
  }
}
```

### Optional: Adapty identity sync

If the app includes Adapty:

```swift
#if canImport(Adapty)
try await MiaMoreAdaptyBridge.identify(customerUserId: appsFlyerCustomerUserId)
#endif
```

---

## Releasing

Apps pin the SDK by git tag, so each release must keep three places in sync:

1. `MiaMoreSDK.version` in `Sources/miamore-swift-sdk/MiaMoreSDK.swift` — the version being released (e.g. `0.1.14`).
2. The install snippet in [Installation](#installation) — the lowest version that has every API this README documents.
3. The git tag `v<version>` on the release commit in `main`.
