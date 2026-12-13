import XCTest
@testable import MicMyDay

@MainActor
final class DisplayWakeLockTests: XCTestCase {
    private final class Ledger {
        var begun = 0
        var ended: [ObjectIdentifier] = []
    }

    private func makeLock(_ ledger: Ledger) -> DisplayWakeLock {
        DisplayWakeLock(
            begin: { _ in ledger.begun += 1; return NSObject() },
            end: { ledger.ended.append(ObjectIdentifier($0)) }
        )
    }

    /// The phase that drives the lock reports "recording" more than once in a
    /// take. A second request while the first is held would never be ended,
    /// and the display would stay awake until the app quit.
    func testHoldingTwiceAsksMacOSOnce() {
        let ledger = Ledger()
        let lock = makeLock(ledger)
        lock.hold(true)
        lock.hold(true)
        XCTAssertEqual(ledger.begun, 1)
        XCTAssertTrue(lock.isHeld)
    }

    func testLettingGoEndsExactlyWhatWasBegun() {
        let ledger = Ledger()
        let lock = makeLock(ledger)
        lock.hold(true)
        lock.hold(false)
        lock.hold(false)
        XCTAssertEqual(ledger.ended.count, 1)
        XCTAssertFalse(lock.isHeld)
    }

    func testLettingGoWithNothingHeldDoesNothing() {
        let ledger = Ledger()
        let lock = makeLock(ledger)
        lock.hold(false)
        XCTAssertEqual(ledger.begun, 0)
        XCTAssertTrue(ledger.ended.isEmpty)
    }

    /// Each recording gets a request of its own, so the one that is ended is
    /// the one belonging to the take that just finished.
    func testASecondRecordingIsHeldAgain() {
        let ledger = Ledger()
        let lock = makeLock(ledger)
        lock.hold(true)
        lock.hold(false)
        lock.hold(true)
        XCTAssertEqual(ledger.begun, 2)
        XCTAssertTrue(lock.isHeld)
    }
}
