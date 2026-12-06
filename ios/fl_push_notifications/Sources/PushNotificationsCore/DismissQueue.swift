import Foundation

/// Dismissals (tap payloads) that happened while no Flutter engine was
/// listening, kept for the next `init`. Bounded: the oldest are dropped past
/// `capacity`. One process-wide lock, as each engine owns its own instance.
public final class DismissQueue {
  public static let key = "push_notifications.pendingDismissals"
  public static let defaultCapacity = 50
  private static let lock = NSLock()

  private let defaults: UserDefaults
  private let capacity: Int

  public init(defaults: UserDefaults, capacity: Int = DismissQueue.defaultCapacity) {
    self.defaults = defaults
    self.capacity = capacity
  }

  public func add(_ payload: String) {
    Self.lock.lock()
    defer { Self.lock.unlock() }
    var entries = defaults.stringArray(forKey: Self.key) ?? []
    entries.append(payload)
    if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
    defaults.set(entries, forKey: Self.key)
  }

  /// Every queued payload, oldest first; the queue is emptied.
  public func take() -> [String] {
    Self.lock.lock()
    defer { Self.lock.unlock() }
    let entries = defaults.stringArray(forKey: Self.key) ?? []
    if !entries.isEmpty { defaults.removeObject(forKey: Self.key) }
    return entries
  }
}
