import Foundation

/// Remembers recently handled FCM message ids across app launches and across
/// engines, so a redelivered push is handled once. Entries are `id<TAB>millis`
/// strings, newest last, at most `capacity` of them and none older than `ttl`.
///
/// Every call takes one process-wide lock: each engine owns its own instance
/// over the same defaults suite.
public final class MessageDedupe {
  public static let key = "push_notifications.seenMessageIds"
  public static let defaultCapacity = 100
  public static let defaultTTL: TimeInterval = 24 * 3600
  private static let lock = NSLock()

  private let defaults: UserDefaults
  private let now: () -> Date
  private let capacity: Int
  private let ttl: TimeInterval

  public init(
    defaults: UserDefaults, now: @escaping () -> Date = Date.init,
    capacity: Int = MessageDedupe.defaultCapacity, ttl: TimeInterval = MessageDedupe.defaultTTL
  ) {
    self.defaults = defaults
    self.now = now
    self.capacity = capacity
    self.ttl = ttl
  }

  /// True when `id` was not seen yet (it is now recorded), false for a duplicate.
  public func claim(_ id: String) -> Bool {
    Self.lock.lock()
    defer { Self.lock.unlock() }
    let k = Self.clean(id)
    let at = now().timeIntervalSince1970
    var entries = load(at)
    if entries.contains(where: { $0.id == k }) { return false }
    entries.append((k, at))
    if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
    save(entries)
    return true
  }

  /// Forgets `id` so a redelivery can be handled (used when showing it failed).
  public func release(_ id: String) {
    Self.lock.lock()
    defer { Self.lock.unlock() }
    let k = Self.clean(id)
    let entries = load(now().timeIntervalSince1970)
    let kept = entries.filter { $0.id != k }
    if kept.count != entries.count { save(kept) }
  }

  private func load(_ at: TimeInterval) -> [(id: String, at: TimeInterval)] {
    var out: [(id: String, at: TimeInterval)] = []
    for line in defaults.stringArray(forKey: Self.key) ?? [] {
      guard let tab = line.lastIndex(of: "\t"), tab != line.startIndex,
        let seen = TimeInterval(line[line.index(after: tab)...])
      else { continue }
      let age = at - seen
      if age >= 0 && age < ttl { out.append((String(line[..<tab]), seen)) }
    }
    return out
  }

  private func save(_ entries: [(id: String, at: TimeInterval)]) {
    defaults.set(entries.map { "\($0.id)\t\($0.at)" }, forKey: Self.key)
  }

  /// Separator characters never appear in FCM ids; map them away to be safe.
  private static func clean(_ id: String) -> String {
    id.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
  }
}
