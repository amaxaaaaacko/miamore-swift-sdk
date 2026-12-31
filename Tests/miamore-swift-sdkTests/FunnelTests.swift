#if os(macOS)
import Foundation
import Testing
import WebKit
@testable import miamore_swift_sdk

@MainActor @Suite struct FunnelTests {
  private final class FakeStore: FunnelStore {
    var bought: [FunnelProduct] = []
    var status = FunnelPurchaseStatus.purchased

    func products(_ items: [FunnelProduct]) async throws -> [String: [String: Any]] {
      Dictionary(uniqueKeysWithValues: items.map { ($0.planId, ["displayPrice": "$4.99 \"wk\""]) })
    }
    func purchase(_ item: FunnelProduct) async throws -> FunnelPurchaseStatus {
      bought.append(item)
      return status
    }
    func restore() async throws -> Bool { false }
  }

  /// Everything a funnel told the app.
  private final class Heard {
    var results: [MiaMoreFunnelResult] = []
    var events: [MiaMoreFunnelEvent] = []
    var unavailable: [String] = []
    var opened: [URL] = []
    /// Lives as long as the test looks at what was heard.
    var server: PageServer?
  }

  /// The same bridge as the real page has: `ask` resolves with the app's answer.
  private static let page = """
    <script>
    const waiting = {}; let last = 0; window.answers = {};
    window.grandioso = { reply: (id, r) => waiting[id](r) };
    window.ask = (method, params = {}) => new Promise((ok) => {
      const id = 'g' + ++last; waiting[id] = ok;
      webkit.messageHandlers.grandioso.postMessage(JSON.stringify({ id, method, params }));
    });
    </script>
    """

  private static func open(
    _ server: PageServer, store: FakeStore = FakeStore(), timeout: TimeInterval = 20
  ) -> (FunnelSession, Heard) {
    let core = StubBackend().core()
    let heard = Heard()
    heard.server = server
    let session = FunnelSession(url: server.url, code: "main", store: store, currentCore: { core }) {
      heard.opened.append($0)
    }
    session.handlers.onClose = { heard.results.append($0) }
    session.handlers.onEvent = { heard.events.append($0) }
    session.handlers.onUnavailable = { heard.unavailable.append($0) }
    session.start(timeout: timeout)
    return (session, heard)
  }

  private static func wait(_ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(15)
    while !condition() {
      try #require(Date() < deadline, "timed out")
      try await Task.sleep(nanoseconds: 20_000_000)
    }
  }

  /// Calls the app from the page and returns its answer as JSON text.
  private static func ask(_ session: FunnelSession, _ call: String) async throws -> String {
    for _ in 0..<200 {
      if (try? await session.webView.evaluateJavaScript("typeof window.ask")) as? String == "function" { break }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    let answer = try await session.webView.callAsyncJavaScript(
      "return JSON.stringify(await window.ask(\(call)))", contentWorld: .page)
    return try #require(answer as? String)
  }

  @Test func theVisitorIdIsTheSameAsInTheReactNativeSDK() throws {
    let token = try #require(UUID(uuidString: "6F1C2D3E-4B5A-4678-9ABC-DEF012345678"))

    #expect(funnelVisitor(of: token) == "9ed0e5b1-03e8-40c8-8d73-3a568a0dd32a")
  }

  @Test func idsOfThePersonAreOnlyAfterTheHash() throws {
    let configuration = MiaMoreSDK.Configuration(
      baseURL: try #require(URL(string: "https://sdk.test")), bundleId: "b", apiKey: "k",
      customerUserId: "user 1&x=2",
      appAccountToken: UUID(uuidString: "6F1C2D3E-4B5A-4678-9ABC-DEF012345678"),
      environment: .sandbox, logLevel: .none)
    let url = try #require(URL(string: "https://edge.test"))
    let session = FunnelSession(url: url, code: "main", locale: "de", store: FakeStore())

    #expect(
      session.address(for: configuration)?.absoluteString
        == "https://edge.test/a/main?platform=ios&v=9ed0"
        + "#visitor=9ed0e5b1-03e8-40c8-8d73-3a568a0dd32a&user=user%201%26x%3D2&lang=de")
  }

  @Test func answersThePageAndTellsHowItEnded() async throws {
    let store = FakeStore()
    let (session, heard) = Self.open(try await PageServer(html: Self.page), store: store)
    let item = "{ planId: 'weekly', productId: 'app.weekly', kind: 'subscription' }"

    #expect(
      try await Self.ask(session, "'products', { items: [\(item)] }")
        == #"{"ok":true,"result":{"weekly":{"displayPrice":"$4.99 \"wk\""}}}"#)
    _ = try await Self.ask(session, "'ready', { protocol: 1 }")
    #expect(session.phase == .ready)
    #expect(try await Self.ask(session, "'purchase', \(item)") == #"{"ok":true,"result":{"status":"purchased"}}"#)
    #expect(store.bought == [FunnelProduct(planId: "weekly", productId: "app.weekly")])
    #expect(try await Self.ask(session, "'restore'") == #"{"ok":true,"result":{"restored":false}}"#)
    #expect(try await Self.ask(session, "'from_the_future'").contains("unsupported_method"))

    _ = try await Self.ask(session, "'event', { type: 'answer', key: 'goals', value: ['a', 'b'] }")
    #expect(heard.events == [.init(type: "answer", properties: ["key": "goals", "value": "a,b"])])
    _ = try await Self.ask(session, "'close', { reason: 'dismissed', answers: { goal: 'x', many: ['a', 'b'] } }")
    #expect(
      heard.results == [
        .init(purchased: true, reason: "dismissed", answers: ["goal": ["x"], "many": ["a", "b"]])
      ])
  }

  @Test func aCancelledPurchaseIsNotAPurchase() async throws {
    let store = FakeStore()
    store.status = .cancelled
    let (session, heard) = Self.open(try await PageServer(html: Self.page), store: store)

    _ = try await Self.ask(session, "'purchase', { planId: 'weekly', productId: 'app.weekly' }")
    _ = try await Self.ask(session, "'close', { reason: 'dismissed', answers: {} }")
    #expect(heard.results.first?.purchased == false)
  }

  @Test func aCrashAfterAPurchaseDoesNotBringThePaywallBack() async throws {
    let (session, heard) = Self.open(try await PageServer(html: Self.page))

    _ = try await Self.ask(session, "'purchase', { planId: 'weekly', productId: 'app.weekly' }")
    session.webViewWebContentProcessDidTerminate(session.webView)
    #expect(heard.results.map(\.purchased) == [true])
    #expect(session.phase != .unavailable)
  }

  @Test func aCrashBeforeAPurchaseGivesWayToTheAppsOwnScreen() async throws {
    let (session, heard) = Self.open(try await PageServer(html: Self.page))

    session.webViewWebContentProcessDidTerminate(session.webView)
    #expect(heard.unavailable == ["crashed"])
    #expect(heard.results.isEmpty)
  }

  @Test func otherAddressesOpenOutsideTheApp() async throws {
    let (session, heard) = Self.open(try await PageServer(html: Self.page))

    _ = try await Self.ask(session, "'openUrl', { url: 'https://example.com/terms' }")
    #expect(try await Self.ask(session, "'openUrl', { url: 'tel:911' }").contains("unsupported_url"))
    _ = try await session.webView.evaluateJavaScript("location.href = 'https://example.com/away'; 1")
    try await Self.wait { heard.opened.count == 2 }
    #expect(heard.opened.map(\.path) == ["/terms", "/away"])
    #expect(session.webView.url?.path == "/a/main")
  }

  @Test func thePageIsAskedForWithTheKeyOfTheApp() async throws {
    let (session, heard) = Self.open(try await PageServer(html: Self.page))

    _ = try await Self.ask(session, "'ready', { protocol: 1 }")
    let head = try #require(heard.server?.requests.first { $0.hasPrefix("GET /a/main?") })
    #expect(head.contains("Authorization: Bearer \(StubBackend.apiKey)\r\n"))
    // Addresses are written to logs.
    #expect(!head.prefix { $0 != "\r\n" }.contains(StubBackend.apiKey))
  }

  @Test func aWrongKeyGivesWayToTheAppsOwnScreen() async throws {
    let (session, heard) = Self.open(try await PageServer(status: 401, html: "{}"))

    try await Self.wait { session.phase == .unavailable }
    #expect(heard.unavailable == ["http_401"])
  }

  @Test func aMissingFunnelGivesWayToTheAppsOwnScreen() async throws {
    let (session, heard) = Self.open(try await PageServer(status: 404, html: "{}"))

    try await Self.wait { session.phase == .unavailable }
    #expect(heard.unavailable == ["http_404"])
  }

  @Test func aPageWithoutPricesGivesWayToTheAppsOwnScreen() async throws {
    let (session, heard) = Self.open(try await PageServer(html: Self.page))

    _ = try? await Self.ask(session, "'failed', { reason: 'no_products: weekly' }")
    try await Self.wait { session.phase == .unavailable }
    #expect(heard.unavailable == ["no_products: weekly"])
  }

  @Test func aPageThatNeverGetsReadyGivesWayToTheAppsOwnScreen() async throws {
    let (session, heard) = Self.open(try await PageServer(html: "<p>stuck</p>"), timeout: 0.5)

    try await Self.wait { session.phase == .unavailable }
    #expect(heard.unavailable == ["timeout"])
  }

  @Test func noConnectionGivesWayToTheAppsOwnScreen() async throws {
    let backend = StubBackend()
    let core = backend.core()
    var reasons: [String] = []
    let url = try #require(URL(string: "http://localhost:9"))
    let session = FunnelSession(url: url, code: "main", store: FakeStore(), currentCore: { core })
    session.handlers.onUnavailable = { reasons.append($0) }
    session.start(timeout: 20)

    try await Self.wait { session.phase == .unavailable }
    #expect(reasons == ["network"])
    #expect(backend.logs.map(\.level) == [.warn])
  }

  @Test func withoutConfigureTheAppsOwnScreenIsShown() throws {
    var reasons: [String] = []
    let url = try #require(URL(string: "https://edge.test"))
    let session = FunnelSession(url: url, code: "main", store: FakeStore(), currentCore: { nil })
    session.handlers.onUnavailable = { reasons.append($0) }
    session.start(timeout: 20)

    #expect(session.phase == .unavailable)
    #expect(reasons == ["not_configured"])
  }
}
#endif
