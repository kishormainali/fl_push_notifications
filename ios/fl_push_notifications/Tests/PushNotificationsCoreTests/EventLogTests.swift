import XCTest

@testable import PushNotificationsCore

final class EventLogTests: XCTestCase {
  private var defaults: UserDefaults!
  private var suite = ""

  override func setUp() {
    super.setUp()
    suite = "pn-events-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suite)
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suite)
    super.tearDown()
  }

  func testEventsRoundTripInOrderAndTakeEmptiesTheLog() {
    let log = EventLog(defaults: defaults)
    log.add(LoggedEvent(type: "received", messageId: "m1", detail: nil, atMillis: 10))
    log.add(LoggedEvent(type: "displayed", messageId: "m1", detail: "ok", atMillis: 20))
    let out = EventLog(defaults: defaults).take()
    XCTAssertEqual(out.map(\.type), ["received", "displayed"])
    XCTAssertNil(out[0].detail)
    XCTAssertEqual(out[1].detail, "ok")
    XCTAssertEqual(out[1].atMillis, 20)
    XCTAssertEqual(log.take(), [])
  }

  func testAbsentAndEmptyFieldsStayDistinctAndSeparatorsSurvive() {
    let log = EventLog(defaults: defaults)
    log.add(LoggedEvent(type: "t", messageId: nil, detail: "", atMillis: 1))
    log.add(LoggedEvent(type: "t", messageId: "a\tb\nc\\d", detail: "x\r\ny", atMillis: 2))
    let out = log.take()
    XCTAssertNil(out[0].messageId)
    XCTAssertEqual(out[0].detail, "")
    XCTAssertEqual(out[1].messageId, "a\tb\nc\\d")
    XCTAssertEqual(out[1].detail, "x\r\ny")
  }

  func testOldestAreDroppedPastCapacity() {
    let log = EventLog(defaults: defaults, capacity: 2)
    for (i, t) in ["a", "b", "c"].enumerated() {
      log.add(LoggedEvent(type: t, messageId: nil, detail: nil, atMillis: Int64(i)))
    }
    XCTAssertEqual(log.take().map(\.type), ["b", "c"])
  }

  func testCorruptLinesAreSkipped() {
    defaults.set(["junk", "only\ttwo", "ok\t\t\t5"], forKey: EventLog.key)
    XCTAssertEqual(EventLog(defaults: defaults).take().map(\.type), ["ok"])
  }
}
