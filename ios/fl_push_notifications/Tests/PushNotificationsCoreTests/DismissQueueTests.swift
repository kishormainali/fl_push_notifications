import XCTest

@testable import PushNotificationsCore

final class DismissQueueTests: XCTestCase {
  private var defaults: UserDefaults!
  private var suite = ""

  override func setUp() {
    super.setUp()
    suite = "pn-dismiss-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suite)
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suite)
    super.tearDown()
  }

  func testTakeReturnsOldestFirstAndEmptiesTheQueue() {
    let q = DismissQueue(defaults: defaults)
    q.add("a")
    q.add("b")
    XCTAssertEqual(DismissQueue(defaults: defaults).take(), ["a", "b"])
    XCTAssertEqual(q.take(), [])
  }

  func testOldestAreDroppedPastCapacity() {
    let q = DismissQueue(defaults: defaults, capacity: 2)
    ["a", "b", "c"].forEach(q.add)
    XCTAssertEqual(q.take(), ["b", "c"])
  }

  func testEmptyQueueYieldsNothing() {
    XCTAssertEqual(DismissQueue(defaults: defaults).take(), [])
  }
}
