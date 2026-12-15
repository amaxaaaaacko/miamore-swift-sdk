import Foundation
import Testing
import UserNotifications
@testable import MiaMoreNotificationService

/// Serves pictures for `img.test`: `/ok.png` is a 1×1 PNG, everything else 404.
final class ImageStub: URLProtocol, @unchecked Sendable {
  // 1×1 transparent PNG.
  static let png = Data(base64Encoded:
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=")!

  override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "img.test" }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let url = request.url!
    let ok = url.path == "/ok.png"
    let response = HTTPURLResponse(
      url: url, statusCode: ok ? 200 : 404, httpVersion: nil,
      headerFields: ["Content-Type": ok ? "image/png" : "text/plain"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: ok ? Self.png : Data("nope".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

final class StubbedService: MiaMoreNotificationService, @unchecked Sendable {
  private let stubbed: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ImageStub.self]
    return URLSession(configuration: config)
  }()
  override var session: URLSession { stubbed }
}

private func push(_ userInfo: [AnyHashable: Any]) -> UNNotificationRequest {
  let content = UNMutableNotificationContent()
  content.title = "Hi"
  content.body = "Come back"
  content.userInfo = userInfo
  return UNNotificationRequest(identifier: "p", content: content, trigger: nil)
}

/// UNNotificationContent is immutable once delivered; the box only carries it across.
struct Delivered: @unchecked Sendable { let content: UNNotificationContent }

private func deliver(_ request: UNNotificationRequest) async -> UNNotificationContent {
  let service = StubbedService()
  return await withCheckedContinuation { (done: CheckedContinuation<Delivered, Never>) in
    service.didReceive(request) { done.resume(returning: Delivered(content: $0)) }
  }.content
}

@Suite("Push picture")
struct NotificationServiceTests {
  @Test("reads only an https image_url")
  func imageURL() {
    #expect(MiaMorePushImage.imageURL(in: ["image_url": "https://cdn.test/a.png"])?.host == "cdn.test")
    #expect(MiaMorePushImage.imageURL(in: ["image_url": " https://cdn.test/a.png "]) != nil)
    #expect(MiaMorePushImage.imageURL(in: ["image_url": "http://cdn.test/a.png"]) == nil)
    #expect(MiaMorePushImage.imageURL(in: ["image_url": "not a url"]) == nil)
    #expect(MiaMorePushImage.imageURL(in: ["image_url": 5]) == nil)
    #expect(MiaMorePushImage.imageURL(in: [:]) == nil)
  }

  @Test("file type from Content-Type, then the URL, else jpg")
  func fileExtension() {
    let url = URL(string: "https://cdn.test/x")!
    #expect(MiaMorePushImage.fileExtension(mimeType: "image/png", url: url) == "png")
    #expect(MiaMorePushImage.fileExtension(mimeType: nil, url: URL(string: "https://c.test/a.GIF")!) == "gif")
    #expect(MiaMorePushImage.fileExtension(mimeType: "application/octet-stream", url: url) == "jpg")
  }

  @Test("a push without a picture is shown as it came")
  func noPicture() async {
    let content = await deliver(push(["tomasso_message_id": "m-1"]))
    #expect(content.title == "Hi")
    #expect(content.body == "Come back")
    #expect(content.attachments.isEmpty)
  }

  @Test("a dead picture link still shows the push, without a picture")
  func deadLink() async {
    let content = await deliver(push(["image_url": "https://img.test/missing.png"]))
    #expect(content.title == "Hi")
    #expect(content.attachments.isEmpty)
  }

  @Test("a picture is attached")
  func attached() async {
    let content = await deliver(push(["image_url": "https://img.test/ok.png"]))
    #expect(content.title == "Hi")
    #expect(content.body == "Come back")
    #expect(content.attachments.count == 1)
    #expect(content.attachments.first?.url.pathExtension == "png")
  }

  @Test("running out of time shows the push as it came, once")
  func timeout() async {
    let service = StubbedService()
    let calls = Counter()
    let request = push(["image_url": "https://img.test/ok.png"])
    let content = await withCheckedContinuation { (done: CheckedContinuation<Delivered, Never>) in
      service.didReceive(request) { content in
        if calls.increment() == 1 { done.resume(returning: Delivered(content: content)) }
      }
      service.serviceExtensionTimeWillExpire()
    }.content
    try? await Task.sleep(nanoseconds: 300_000_000)
    #expect(content.title == "Hi")
    #expect(calls.value == 1)
  }
}

final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var n = 0
  func increment() -> Int { lock.withLock { n += 1; return n } }
  var value: Int { lock.withLock { n } }
}
