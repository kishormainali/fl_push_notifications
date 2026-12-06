import Flutter
import PushNotificationsCore
import UIKit
import UserNotifications

/// Native implementation of `PushHostApi` on iOS.
/// Hands the delivered list back from a callback to a blocking caller.
private final class DeliveredBox: @unchecked Sendable { var entries: [DeliveredEntry] = [] }

final class PushHostApiImpl: PushHostApi {
  static let imageTimeout: TimeInterval = 10
  static let imageMaxBytes: Int64 = 5 * 1024 * 1024

  private let badge: BadgeHandler
  private let storage: PushStorage
  private let taps: TapRouter
  private let deliverTap: TapRouter.Deliver
  private let downloader: ImageDownloading

  init(
    badge: BadgeHandler, storage: PushStorage, taps: TapRouter,
    deliverTap: @escaping TapRouter.Deliver,
    downloader: ImageDownloading = ImageDownloader.shared
  ) {
    self.deliverTap = deliverTap
    self.badge = badge
    self.storage = storage
    self.taps = taps
    self.downloader = downloader
  }

  func isBadgeSupported() throws -> Bool { badge.isBadgeSupported() }
  func setBadgeCount(count: Int64) throws { badge.setBadgeCount(count) }
  func getBadgeCount() throws -> Int64? { badge.getBadgeCount() }
  func clearBadge() throws { badge.clearBadge() }
  func incrementBadge() throws -> Int64 { badge.incrementBadge() }
  // iOS has no notification channels.
  func createChannel(c: ChannelConfig) throws {}
  func deleteChannel(id: String) throws {}
  func getLastLaunchId() throws -> String? { storage.getLastLaunchId() }
  func setLastLaunchId(id: String) throws { storage.setLastLaunchId(id) }
  func saveBackgroundConfig(config: BackgroundConfigMsg) throws {
    storage.saveBackgroundConfig(config)
  }
  func loadBackgroundConfig() throws -> BackgroundConfigMsg? { storage.loadBackgroundConfig() }
  func cancelNotification(id: Int64) throws {
    let identifier = NotificationBuilder.requestIdentifier(for: id)
    let center = UNUserNotificationCenter.current()
    center.removeDeliveredNotifications(withIdentifiers: [identifier])
    center.removePendingNotificationRequests(withIdentifiers: [identifier])
  }

  func cancelGroup(groupKey: String) throws {
    Task {
      let ids = DeliveredNotifications.identifiers(
        inGroup: groupKey, in: await Self.delivered())
      UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
    }
  }

  func cancelAll() throws {
    let center = UNUserNotificationCenter.current()
    center.removeAllDeliveredNotifications()
    center.removeAllPendingNotificationRequests()
  }

  func getActivePayloads() throws -> [String] {
    // The Pigeon call is synchronous; the delivered list is asynchronous.
    let box = DeliveredBox()
    let done = DispatchSemaphore(value: 0)
    UNUserNotificationCenter.current().getDeliveredNotifications { notifications in
      box.entries = Self.entries(from: notifications)
      done.signal()
    }
    _ = done.wait(timeout: .now() + 2)
    return DeliveredNotifications.payloads(in: box.entries)
  }

  // iOS reports the permission through firebase_messaging; there are no channels.
  func areNotificationsEnabled() throws -> Bool { true }
  func isChannelBlocked(id: String) throws -> Bool { false }

  @MainActor
  func openNotificationSettings(channelId: String?) async throws {
    // The notification page needs iOS 16; earlier systems open the app's page.
    var target = UIApplication.openSettingsURLString
    if #available(iOS 16.0, *) { target = UIApplication.openNotificationSettingsURLString }
    guard let url = URL(string: target) else { return }
    await UIApplication.shared.open(url)
  }

  func recordEvents(events: [PushEventMsg]) throws {
    for event in events {
      storage.events.add(
        LoggedEvent(
          type: event.type, messageId: event.messageId, detail: event.detail,
          atMillis: event.atMillis))
    }
  }

  func takeEvents() throws -> [PushEventMsg] {
    storage.events.take().map {
      PushEventMsg(type: $0.type, messageId: $0.messageId, detail: $0.detail, atMillis: $0.atMillis)
    }
  }

  private static func delivered() async -> [DeliveredEntry] {
    await withCheckedContinuation { c in
      UNUserNotificationCenter.current().getDeliveredNotifications {
        c.resume(returning: entries(from: $0))
      }
    }
  }

  private static func entries(from notifications: [UNNotification]) -> [DeliveredEntry] {
    notifications.map {
      DeliveredEntry(
        identifier: $0.request.identifier, thread: $0.request.content.threadIdentifier,
        payload: $0.request.content.userInfo[NotificationBuilder.payloadKey] as? String)
    }
  }

  func takePendingDismissals() throws -> [String] { storage.dismissals.take() }
  func claimMessageId(id: String) throws -> Bool { storage.messageIds.claim(id) }
  func releaseMessageId(id: String) throws { storage.messageIds.release(id) }
  /// Called by Dart's `init` (after it registered the tap handler): binds live
  /// tap delivery to this engine and returns the launch tap.
  func consumeLaunchPayload() throws -> String? {
    taps.consumeLaunchPayload(deliver: deliverTap)?.payload
  }

  func resolveLocalizedString(key: String, args: [String]) throws -> String? {
    LocalizedStrings.resolve(key: key, args: args)
  }

  /// Posts the notification with an id-derived identifier, so the same id
  /// replaces the earlier one. Big-picture images are downloaded first and
  /// any image failure falls back to text-only; with `imageFirst` off the
  /// text is posted at once and then replaced, silently, by the version with
  /// the picture (if the image never arrives the text stays).
  func showNotification(content: NotificationContent) async throws {
    let url = content.imageStyle == .bigPicture ? (content.imageUrl ?? "") : ""
    guard !url.isEmpty else { return try await post(content, imageFile: nil, silent: false) }

    let config = storage.loadBackgroundConfig()
    let httpsOnly = config?.imageHttpsOnly ?? true
    if config?.imageFirst == false {
      try await post(content, imageFile: nil, silent: false)
      guard let file = await download(url, httpsOnly: httpsOnly) else {
        recordImageFallback(content, "image unavailable")
        return
      }
      // The attachment is a copy, so the download is removed once posted.
      defer { try? FileManager.default.removeItem(at: file) }
      do {
        try await post(content, imageFile: file, silent: true)
      } catch {
        NSLog("fl_push_notifications: adding the image failed, keeping the text notification: \(error)")
        recordImageFallback(content, "image post failed")
      }
      return
    }

    let file = await download(url, httpsOnly: httpsOnly)
    if file == nil { recordImageFallback(content, "image unavailable") }
    defer { if let file { try? FileManager.default.removeItem(at: file) } }
    try await post(content, imageFile: file, silent: false)
  }

  private func recordImageFallback(_ c: NotificationContent, _ detail: String) {
    storage.events.add(
      LoggedEvent(
        type: "imageFallback", messageId: (c.extras["messageId"] ?? nil) as? String ?? String(c.id),
        detail: detail, atMillis: Int64(Date().timeIntervalSince1970 * 1000)))
  }

  private func download(_ url: String, httpsOnly: Bool) async -> URL? {
    await downloader.download(
      url: url, timeout: Self.imageTimeout, maxBytes: Self.imageMaxBytes, httpsOnly: httpsOnly)
  }

  private func post(_ content: NotificationContent, imageFile: URL?, silent: Bool) async throws {
    let spec = Self.spec(content, imageFile: imageFile, silent: silent)
    await NotificationCategories.register(for: spec.actions)
    let request = UNNotificationRequest(
      identifier: NotificationBuilder.requestIdentifier(for: content.id),
      content: NotificationBuilder.build(spec),
      trigger: nil)
    do {
      // Removes the temp attachment copy when the add fails.
      try await NotificationBuilder.post(request) { try await UNUserNotificationCenter.current().add($0) }
    } catch {
      throw PigeonError(code: "show-failed", message: "\(error)", details: nil)
    }
  }

  func downloadImage(url: String, timeoutMs: Int64, maxBytes: Int64, httpsOnly: Bool) async throws -> String? {
    await downloader.download(
      url: url, timeout: Double(max(timeoutMs, 1)) / 1000, maxBytes: maxBytes, httpsOnly: httpsOnly
    )?.path
  }

  static func spec(_ c: NotificationContent, imageFile: URL?, silent: Bool = false) -> NotificationSpec {
    var data: [String: String?] = [:]
    for (k, v) in c.data {
      if let k { data[k] = v }
    }
    let messageId = (c.extras["messageId"] ?? nil) as? String
    return NotificationSpec(
      id: c.id, title: c.title, body: c.body, channelId: c.channelId, data: data,
      imageUrl: c.imageUrl, badge: c.badge.map { Int(clamping: $0) }, messageId: messageId,
      imageFile: imageFile, groupKey: c.groupKey,
      actions: c.actions.map { NotificationActionSpec(id: $0.id, title: $0.title) }, silent: silent)
  }
}
