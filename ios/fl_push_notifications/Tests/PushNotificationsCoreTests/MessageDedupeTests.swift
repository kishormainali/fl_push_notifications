import XCTest

@testable import PushNotificationsCore

final class MessageDedupeTests: XCTestCase {
  private var defaults: UserDefaults!
  private var suite = ""
  private var clock = Date(timeIntervalSince1970: 1_000_000)

  override func setUp() {
    super.setUp()
    suite = "pn-dedupe-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suite)
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suite)
    super.tearDown()
  }

  private func dedupe(capacity: Int = 100, ttl: TimeInterval = 1000) -> MessageDedupe {
    MessageDedupe(defaults: defaults, now: { self.clock }, capacity: capacity, ttl: ttl)
  }

  func testFirstClaimWinsAndSameIdIsADuplicate() {
    let d = dedupe()
    XCTAssertTrue(d.claim("a"))
    XCTAssertFalse(d.claim("a"))
    XCTAssertTrue(d.claim("b"))
  }

  func testAnotherInstanceSeesEarlierClaims() {
    XCTAssertTrue(dedupe().claim("a"))
    XCTAssertFalse(dedupe().claim("a"))
  }

  func testReleaseAllowsClaimingAgain() {
    let d = dedupe()
    _ = d.claim("a")
    d.release("a")
    XCTAssertTrue(d.claim("a"))
  }

  func testCapacityEvictsTheOldest() {
    let d = dedupe(capacity: 2)
    _ = d.claim("a")
    _ = d.claim("b")
    _ = d.claim("c")
    XCTAssertTrue(d.claim("a"), "a was evicted")
    XCTAssertFalse(d.claim("c"))
  }

  func testIdsExpireAfterTheTTL() {
    let d = dedupe(ttl: 1000)
    _ = d.claim("a")
    clock = clock.addingTimeInterval(999)
    XCTAssertFalse(d.claim("a"))
    clock = clock.addingTimeInterval(1000)
    XCTAssertTrue(d.claim("a"), "expired")
  }

  func testSeparatorCharactersRoundTrip() {
    let d = dedupe()
    XCTAssertTrue(d.claim("0:1\t2\n3"))
    XCTAssertFalse(d.claim("0:1\t2\n3"))
  }

  func testCorruptStoredDataIsIgnored() {
    defaults.set(["garbage", "\t5", "x\tnotanumber"], forKey: MessageDedupe.key)
    XCTAssertTrue(dedupe().claim("a"))
  }

  func testConcurrentClaimsOfOneIdHaveOneWinner() {
    let lock = NSLock()
    var winners = 0
    DispatchQueue.concurrentPerform(iterations: 32) { _ in
      if dedupe().claim("same") {
        lock.lock()
        winners += 1
        lock.unlock()
      }
    }
    XCTAssertEqual(winners, 1)
  }
}
