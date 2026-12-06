import Foundation

/// A delivered notification reduced to what cancelling and inspecting need.
public struct DeliveredEntry: Equatable {
  public var identifier: String
  /// `threadIdentifier`: the group key, or the channel id when ungrouped.
  public var thread: String
  /// The plugin's tap payload (`NotificationBuilder.payloadKey`), nil for
  /// notifications this plugin did not post.
  public var payload: String?

  public init(identifier: String, thread: String, payload: String?) {
    self.identifier = identifier
    self.thread = thread
    self.payload = payload
  }
}

/// Selection rules over the delivered notifications. Only notifications the
/// plugin posted (they carry a payload) are ever picked.
public enum DeliveredNotifications {
  public static func identifiers(inGroup key: String, in entries: [DeliveredEntry]) -> [String] {
    entries.filter { $0.payload != nil && $0.thread == key }.map(\.identifier)
  }

  public static func payloads(in entries: [DeliveredEntry]) -> [String] {
    entries.compactMap(\.payload)
  }
}
