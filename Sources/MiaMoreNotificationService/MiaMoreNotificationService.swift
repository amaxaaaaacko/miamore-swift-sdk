// Pictures in MiaMore (Tomasso) pushes on iOS.
//
// A push with a picture carries `image_url` (https) and `aps.mutable-content: 1`.
// iOS then hands it to the app's Notification Service Extension, which has about
// 30 seconds to change it. This class downloads the picture and attaches it.
//
// Without a picture, or when the download fails or runs out of time, the push is
// shown exactly as it came: the extension never drops or delays a push.
//
// This module does not depend on the main SDK and uses only extension-safe API.
import Foundation
@preconcurrency import UserNotifications

/// Notification Service Extension that adds the picture of a MiaMore push.
///
/// In the extension target, make the principal class a subclass:
/// ```swift
/// import MiaMoreNotificationService
/// final class NotificationService: MiaMoreNotificationService {}
/// ```
open class MiaMoreNotificationService: UNNotificationServiceExtension, @unchecked Sendable {
  /// Session for the download; tests swap it.
  open var session: URLSession { .shared }
  /// Seconds to wait for the picture; iOS gives the extension about 30 in all.
  open var downloadTimeout: TimeInterval { 25 }

  private let lock = NSLock()
  private var contentHandler: ((UNNotificationContent) -> Void)?
  private var bestAttempt: UNNotificationContent?
  private var task: URLSessionDownloadTask?

  open override func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    lock.withLock {
      self.contentHandler = contentHandler
      self.bestAttempt = request.content
    }
    guard let url = MiaMorePushImage.imageURL(in: request.content.userInfo) else {
      finish(with: request.content)
      return
    }
    var download = URLRequest(url: url)
    download.timeoutInterval = downloadTimeout
    let task = session.downloadTask(with: download) { [weak self] file, response, error in
      guard let self else { return }
      guard error == nil,
            let file,
            let attachment = MiaMorePushImage.attachment(file: file, response: response, url: url),
            let content = request.content.mutableCopy() as? UNMutableNotificationContent
      else {
        self.finish(with: request.content)
        return
      }
      content.attachments = [attachment]
      self.finish(with: content)
    }
    lock.withLock { self.task = task }
    task.resume()
  }

  /// iOS is about to stop the extension: show the push as it came.
  open override func serviceExtensionTimeWillExpire() {
    let (task, content) = lock.withLock { (self.task, self.bestAttempt) }
    task?.cancel()
    if let content { finish(with: content) }
  }

  /// Hands the content to iOS once; later calls do nothing.
  private func finish(with content: UNNotificationContent) {
    let handler = lock.withLock { () -> ((UNNotificationContent) -> Void)? in
      defer { contentHandler = nil; task = nil }
      return contentHandler
    }
    handler?(content)
  }
}

/// The parts of the picture handling that do not need iOS to run.
public enum MiaMorePushImage {
  /// Key of the picture URL in a MiaMore push.
  public static let imageURLKey = "image_url"

  /// The picture URL of a push, when there is one and it is https.
  public static func imageURL(in userInfo: [AnyHashable: Any]) -> URL? {
    guard let raw = (userInfo[imageURLKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
          let url = URL(string: raw),
          url.scheme?.lowercased() == "https",
          url.host?.isEmpty == false
    else { return nil }
    return url
  }

  /// iOS picks the attachment type by file extension: take it from the
  /// Content-Type, else from the URL, else assume JPEG.
  static func fileExtension(mimeType: String?, url: URL) -> String {
    switch mimeType?.lowercased() {
    case "image/jpeg", "image/jpg": return "jpg"
    case "image/png": return "png"
    case "image/gif": return "gif"
    case "image/heic": return "heic"
    case "image/webp": return "webp"
    default: break
    }
    let ext = url.pathExtension.lowercased()
    return ["jpg", "jpeg", "png", "gif", "heic", "webp"].contains(ext) ? ext : "jpg"
  }

  /// Moves a downloaded picture where iOS can read it and wraps it as an attachment.
  /// Nil for a non-2xx answer or a file iOS refuses.
  static func attachment(file: URL, response: URLResponse?, url: URL) -> UNNotificationAttachment? {
    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
    let ext = fileExtension(mimeType: response?.mimeType, url: url)
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("miamore-push-\(UUID().uuidString)", isDirectory: true)
    let target = dir.appendingPathComponent("image.\(ext)")
    do {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try FileManager.default.moveItem(at: file, to: target)
      return try UNNotificationAttachment(identifier: "miamore-image", url: target, options: nil)
    } catch {
      try? FileManager.default.removeItem(at: dir)
      return nil
    }
  }
}
