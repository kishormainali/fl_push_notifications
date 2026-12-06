import XCTest

@testable import PushNotificationsCore

final class DeliveredNotificationsTests: XCTestCase {
  private let entries = [
    DeliveredEntry(identifier: "a", thread: "chat", payload: "pa"),
    DeliveredEntry(identifier: "b", thread: "chat", payload: nil),  // another plugin's
    DeliveredEntry(identifier: "c", thread: "news", payload: "pc"),
  ]

  func testGroupSelectionPicksOnlyThePluginsOwnNotificationsOfThatThread() {
    XCTAssertEqual(DeliveredNotifications.identifiers(inGroup: "chat", in: entries), ["a"])
    XCTAssertEqual(DeliveredNotifications.identifiers(inGroup: "none", in: entries), [])
  }

  func testPayloadsSkipForeignNotifications() {
    XCTAssertEqual(DeliveredNotifications.payloads(in: entries), ["pa", "pc"])
  }
}
