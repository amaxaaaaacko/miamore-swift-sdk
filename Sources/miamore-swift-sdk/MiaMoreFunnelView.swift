#if canImport(StoreKit) && canImport(WebKit) && (os(iOS) || os(macOS))
import SwiftUI
import WebKit

/// A funnel from the Grandioso Mafioso admin. Screens, texts, products and tests change there without
/// an app release. Call `MiaMoreSDK.configure` first.
///
/// `fallback` is the app's own paywall. It is shown when the funnel or any store price did not load in
/// time, so the user never sees wrong prices or an empty screen.
@MainActor
public struct MiaMoreFunnelView<Fallback: View>: View {
  @StateObject private var session: FunnelSession
  private let handlers: FunnelSession.Handlers
  private let timeout: TimeInterval
  private let fallback: Fallback

  /// - Parameters:
  ///   - url: Funnel service address from the funnel's "Подключение" tab.
  ///   - code: Funnel code from the same tab.
  ///   - locale: Preferred language, e.g. `de`. Default: the phone's.
  ///   - timeout: Seconds to wait for the first screen before `fallback`.
  ///   - requestPush: Asks for push permission. Without it, push screens go on without asking.
  ///   - onEvent: Every step of the user, for the app's own analytics.
  ///   - onUnavailable: Why `fallback` is shown.
  ///   - onClose: The funnel is over; close the screen.
  public init(
    url: URL,
    code: String,
    locale: String? = nil,
    timeout: TimeInterval = 8,
    requestPush: (() async -> Bool)? = nil,
    onEvent: @escaping (MiaMoreFunnelEvent) -> Void = { _ in },
    onUnavailable: @escaping (String) -> Void = { _ in },
    onClose: @escaping (MiaMoreFunnelResult) -> Void,
    @ViewBuilder fallback: () -> Fallback
  ) {
    _session = StateObject(wrappedValue: FunnelSession(url: url, code: code, locale: locale))
    handlers = .init(
      onClose: onClose, onEvent: onEvent, onUnavailable: onUnavailable, requestPush: requestPush)
    self.timeout = timeout
    self.fallback = fallback()
  }

  public var body: some View {
    if session.phase == .unavailable {
      fallback
    } else {
      ZStack {
        FunnelWebView(webView: session.webView)
          .ignoresSafeArea()
        if session.phase == .loading { ProgressView() }
      }
      .onAppear {
        session.handlers = handlers
        session.start(timeout: timeout)
      }
    }
  }
}

#if os(iOS)
private struct FunnelWebView: UIViewRepresentable {
  let webView: WKWebView
  func makeUIView(context: Context) -> WKWebView { webView }
  func updateUIView(_ view: WKWebView, context: Context) {}
}
#else
private struct FunnelWebView: NSViewRepresentable {
  let webView: WKWebView
  func makeNSView(context: Context) -> WKWebView { webView }
  func updateNSView(_ view: WKWebView, context: Context) {}
}
#endif
#endif
