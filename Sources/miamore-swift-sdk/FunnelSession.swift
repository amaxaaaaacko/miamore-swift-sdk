#if canImport(StoreKit) && canImport(WebKit) && (os(iOS) || os(macOS))
import Foundation
import WebKit

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// How a funnel ended.
public struct MiaMoreFunnelResult: Sendable, Equatable {
  /// The user bought or restored something in this funnel. Not the same as `reason`: after a purchase
  /// the funnel may show one more offer, and closing that one is `dismissed`.
  public let purchased: Bool
  /// `purchased`, `restored`, `dismissed`, `completed` or a reason named in the funnel.
  public let reason: String
  /// Quiz answers by question id. A single choice is an array of one.
  public let answers: [String: [String]]
}

/// Something the user did in the funnel, for the app's own analytics.
public struct MiaMoreFunnelEvent: Sendable, Equatable {
  /// `started`, `screen`, `answer`, `outcome`, `failed` or `closed`.
  public let type: String
  /// The rest of the event, e.g. `screen`, `outcome`, `planId`. Several values are joined by commas.
  public let properties: [String: String]
}

/// One opened funnel: the web view with the page, and the app's side of the bridge.
///
///   page -> app: `{ id, method, params }` as JSON text
///   app -> page: `window.grandioso.reply(id, { ok, result | error })`
@MainActor
final class FunnelSession: NSObject, ObservableObject {
  enum Phase: Equatable { case loading, ready, unavailable }

  struct Handlers {
    var onClose: (MiaMoreFunnelResult) -> Void = { _ in }
    var onEvent: (MiaMoreFunnelEvent) -> Void = { _ in }
    var onUnavailable: (String) -> Void = { _ in }
    var requestPush: (() async -> Bool)?
  }

  private enum BridgeError: String, Error {
    case unsupportedMethod = "unsupported_method"
    case unsupportedURL = "unsupported_url"
    case badRequest = "bad_request"
  }

  private static let externalSchemes: Set<String> = ["https", "http", "mailto"]

  @Published private(set) var phase: Phase = .loading
  var handlers = Handlers()
  let webView: WKWebView

  private let page: URL
  private let locale: String?
  private let store: FunnelStore
  private let currentCore: @MainActor () -> MiaMoreCore?
  private let openExternal: @MainActor (URL) -> Void
  private var purchased = false
  private var timeoutTask: Task<Void, Never>?

  init(
    url: URL,
    code: String,
    locale: String? = nil,
    store: FunnelStore = StoreKitFunnelStore(),
    currentCore: @escaping @MainActor () -> MiaMoreCore? = { MiaMoreSDK.core },
    openExternal: @escaping @MainActor (URL) -> Void = FunnelSession.openOutside
  ) {
    page = url.appendingPathComponent("a").appendingPathComponent(code)
    self.locale = locale
    self.store = store
    self.currentCore = currentCore
    self.openExternal = openExternal

    let configuration = WKWebViewConfiguration()
    configuration.mediaTypesRequiringUserActionForPlayback = []
    #if os(iOS)
    configuration.allowsInlineMediaPlayback = true
    #endif
    webView = WKWebView(frame: .zero, configuration: configuration)
    super.init()

    configuration.userContentController.add(WeakScriptHandler(self), name: "grandioso")
    webView.navigationDelegate = self
    webView.uiDelegate = self
    #if os(iOS)
    // The page paints its own background, also under the status bar.
    webView.isOpaque = false
    webView.backgroundColor = .clear
    webView.scrollView.backgroundColor = .clear
    webView.scrollView.contentInsetAdjustmentBehavior = .never
    webView.scrollView.bounces = false
    #endif
  }

  func start(timeout: TimeInterval) {
    guard timeoutTask == nil else { return }
    guard let configuration = currentCore()?.configuration, let request = request(for: configuration) else {
      return unavailable("not_configured")
    }
    timeoutTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
      guard !Task.isCancelled, let self, self.phase == .loading else { return }
      self.unavailable("timeout")
    }
    webView.load(request)
  }

  /// The service gives a funnel only to builds with an SDK key of the same application.
  func request(for configuration: MiaMoreSDK.Configuration) -> URLRequest? {
    guard let address = address(for: configuration) else { return nil }
    var request = URLRequest(url: address)
    request.setValue("Bearer \(configuration.apiKey)", forHTTPHeaderField: "Authorization")
    return request
  }

  /// Ids are only after the `#`: that part never leaves the phone.
  func address(for configuration: MiaMoreSDK.Configuration) -> URL? {
    let visitor = funnelVisitor(of: configuration.appAccountToken)
    var about = [("visitor", visitor), ("user", configuration.customerUserId)]
    if let locale { about.append(("lang", locale)) }
    if handlers.requestPush != nil { about.append(("push", "1")) }

    let unreserved = CharacterSet(charactersIn: "-._~").union(.alphanumerics)
    var parts = URLComponents(url: page, resolvingAgainstBaseURL: false)
    parts?.queryItems = [
      URLQueryItem(name: "platform", value: "ios"),
      URLQueryItem(name: "v", value: String(visitor.prefix(4))),
    ]
    parts?.percentEncodedFragment = about
      .map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")" }
      .joined(separator: "&")
    return parts?.url
  }

  private var log: MiaMoreLog { currentCore()?.log ?? MiaMoreLog() }

  private func unavailable(_ reason: String) {
    guard phase != .unavailable else { return }
    log.log(.warn, "funnel is unavailable (\(reason)), showing the app's own screen")
    timeoutTask?.cancel()
    phase = .unavailable
    webView.stopLoading()
    handlers.onUnavailable(reason)
  }

  // MARK: - Bridge

  fileprivate func received(_ message: WKScriptMessage) {
    // Only our own page may ask to buy something.
    guard message.frameInfo.isMainFrame, let from = message.frameInfo.request.url, isPage(from),
      let text = message.body as? String,
      let call = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
      let id = call["id"] as? String, let method = call["method"] as? String
    else { return }

    let params = call["params"] as? [String: Any] ?? [:]
    Task {
      do {
        reply(id, ["ok": true, "result": try await answer(method, params) ?? NSNull()])
      } catch {
        let reason = (error as? BridgeError)?.rawValue ?? MiaMoreLog.summary(of: error)
        log.log(.warn, "funnel: \(method) failed (\(reason))")
        reply(id, ["ok": false, "error": reason])
      }
    }
  }

  private func answer(_ method: String, _ params: [String: Any]) async throws -> Any? {
    switch method {
    case "products":
      return try await store.products(Self.decode([FunnelProduct].self, params["items"]))
    case "purchase":
      let status = try await store.purchase(Self.decode(FunnelProduct.self, params))
      if status == .purchased { purchased = true }
      return ["status": status.rawValue]
    case "restore":
      let restored = try await store.restore()
      if restored { purchased = true }
      return ["restored": restored]
    case "requestPush":
      return ["granted": await handlers.requestPush?() ?? false]
    case "openUrl":
      guard let url = (params["url"] as? String).flatMap(URL.init(string:)), Self.isExternal(url) else {
        throw BridgeError.unsupportedURL
      }
      openExternal(url)
    case "ready":
      if phase == .loading {
        timeoutTask?.cancel()
        phase = .ready
      }
    case "failed":
      unavailable(params["reason"] as? String ?? "failed")
    case "close":
      handlers.onClose(
        MiaMoreFunnelResult(
          purchased: purchased,
          reason: params["reason"] as? String ?? "dismissed",
          answers: (params["answers"] as? [String: Any] ?? [:]).mapValues(Self.strings)
        ))
    case "event":
      var properties = params
      let type = properties.removeValue(forKey: "type") as? String ?? ""
      handlers.onEvent(
        MiaMoreFunnelEvent(
          type: type,
          properties: properties.mapValues { Self.strings($0).joined(separator: ",") }
        ))
    default:
      // The page is newer than this SDK.
      throw BridgeError.unsupportedMethod
    }
    return nil
  }

  private func reply(_ id: String, _ payload: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: [id, payload], options: .sortedKeys),
      let arguments = String(data: data, encoding: .utf8)
    else { return }
    webView.evaluateJavaScript("window.grandioso && window.grandioso.reply(...\(arguments)); null")
  }

  private static func decode<T: Decodable>(_ type: T.Type, _ value: Any?) throws -> T {
    guard let value, JSONSerialization.isValidJSONObject(value) else { throw BridgeError.badRequest }
    return try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: value))
  }

  private static func strings(_ value: Any) -> [String] {
    (value as? [Any] ?? [value]).map { "\($0)" }
  }

  // MARK: - Addresses

  private func isPage(_ url: URL) -> Bool {
    url.scheme == page.scheme && url.host == page.host && url.port == page.port && url.path == page.path
  }

  private static func isExternal(_ url: URL) -> Bool {
    externalSchemes.contains(url.scheme?.lowercased() ?? "")
  }

  static func openOutside(_ url: URL) {
    #if canImport(UIKit)
    UIApplication.shared.open(url)
    #elseif canImport(AppKit)
    NSWorkspace.shared.open(url)
    #endif
  }
}

extension FunnelSession: WKNavigationDelegate, WKUIDelegate {
  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction
  ) async -> WKNavigationActionPolicy {
    guard let url = action.request.url else { return .cancel }
    if let frame = action.targetFrame, !frame.isMainFrame || isPage(url) { return .allow }
    if Self.isExternal(url) { openExternal(url) }
    return .cancel
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor response: WKNavigationResponse
  ) async -> WKNavigationResponsePolicy {
    let status = (response.response as? HTTPURLResponse)?.statusCode ?? 200
    if response.isForMainFrame, status >= 400 {
      unavailable("http_\(status)")
      return .cancel
    }
    return .allow
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
  ) {
    if phase == .loading { unavailable("network") }
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    if phase == .loading { unavailable("network") }
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    // Whoever has just paid must not see a paywall again.
    if purchased {
      handlers.onClose(MiaMoreFunnelResult(purchased: true, reason: "purchased", answers: [:]))
    } else {
      unavailable("crashed")
    }
  }
}

/// `WKUserContentController` keeps its handlers alive; this lets the session go.
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
  weak var session: FunnelSession?

  init(_ session: FunnelSession) { self.session = session }

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    session?.received(message)
  }
}
#endif
