import Foundation

/// A diagnostics event as kept in the log.
public struct LoggedEvent: Equatable {
  public var type: String
  public var messageId: String?
  public var detail: String?
  public var atMillis: Int64

  public init(type: String, messageId: String?, detail: String?, atMillis: Int64) {
    self.type = type
    self.messageId = messageId
    self.detail = detail
    self.atMillis = atMillis
  }
}

/// A bounded log of diagnostics events, so events raised in the background
/// isolate or in native code reach the main isolate later. Each event is one
/// string `type TAB messageId TAB detail TAB millis`; an absent field is empty
/// and a present one starts with `~`; tabs, line breaks and backslashes inside
/// values are escaped. One process-wide lock.
public final class EventLog {
  public static let key = "push_notifications.events"
  public static let defaultCapacity = 200
  private static let lock = NSLock()

  private let defaults: UserDefaults
  private let capacity: Int

  public init(defaults: UserDefaults, capacity: Int = EventLog.defaultCapacity) {
    self.defaults = defaults
    self.capacity = capacity
  }

  public func add(_ e: LoggedEvent) {
    Self.lock.lock()
    defer { Self.lock.unlock() }
    var lines = defaults.stringArray(forKey: Self.key) ?? []
    lines.append(Self.encode(e))
    if lines.count > capacity { lines.removeFirst(lines.count - capacity) }
    defaults.set(lines, forKey: Self.key)
  }

  /// Every logged event, oldest first; the log is emptied.
  public func take() -> [LoggedEvent] {
    Self.lock.lock()
    defer { Self.lock.unlock() }
    let lines = defaults.stringArray(forKey: Self.key) ?? []
    if !lines.isEmpty { defaults.removeObject(forKey: Self.key) }
    return lines.compactMap(Self.decode)
  }

  static func encode(_ e: LoggedEvent) -> String {
    [esc(e.type), opt(e.messageId), opt(e.detail), String(e.atMillis)].joined(separator: "\t")
  }

  static func decode(_ line: String) -> LoggedEvent? {
    let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    guard f.count == 4, let at = Int64(f[3]) else { return nil }
    return LoggedEvent(type: unesc(f[0]), messageId: unopt(f[1]), detail: unopt(f[2]), atMillis: at)
  }

  private static func opt(_ s: String?) -> String { s.map { "~" + esc($0) } ?? "" }
  private static func unopt(_ s: String) -> String? { s.hasPrefix("~") ? unesc(String(s.dropFirst())) : nil }

  private static func esc(_ s: String) -> String {
    s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\t", with: "\\t")
      .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\r")
  }

  private static func unesc(_ s: String) -> String {
    var out = ""
    var it = s.makeIterator()
    while let c = it.next() {
      guard c == "\\", let n = it.next() else {
        out.append(c)
        continue
      }
      switch n {
      case "t": out.append("\t")
      case "n": out.append("\n")
      case "r": out.append("\r")
      default: out.append(n)
      }
    }
    return out
  }
}
