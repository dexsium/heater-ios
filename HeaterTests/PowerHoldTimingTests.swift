import XCTest
@testable import Heater

final class PowerHoldTimingTests: XCTestCase {
    func testProgressAndExactlyOneCompletionAtEachFrameRate() {
        for fps in [10, 30, 60, 120] {
            var hold = PowerHold()
            hold.begin(at: 100)
            var deliveries = 0
            for frame in 0...(6 * fps) {
                let elapsed = Double(frame) / Double(fps)
                let progress = hold.advance(at: 100 + elapsed, inside: true)
                if progress == 1 { deliveries += 1 }
                XCTAssertEqual(progress, elapsed > 3 ? 0 : CGFloat(elapsed / 3), accuracy: 1e-8)
                XCTAssertEqual(deliveries, elapsed < 3 ? 0 : 1)
            }
        }
    }

    func testEarlyReleaseOrExitCannotResumeWithoutNewTouch() {
        for elapsed in [0, 0.05, 1.5, 2.999] {
            var hold = PowerHold()
            hold.begin(at: 1)
            XCTAssertLessThan(hold.advance(at: 1 + elapsed, inside: true), 1)
            hold.cancel()
            XCTAssertEqual(hold.advance(at: 6, inside: true), 0)
            hold.begin(at: 7)
            XCTAssertEqual(hold.advance(at: 7 + elapsed, inside: false), 0)
            XCTAssertEqual(hold.advance(at: 10, inside: true), 0)
            hold.begin(at: 11)
            XCTAssertEqual(hold.advance(at: 12.5, inside: true), 0.5)
            XCTAssertEqual(hold.advance(at: 14, inside: true), 1)
        }
    }

    func testNoDoubleDeliveryWhenTimerAndFrameCoincide() {
        var hold = PowerHold()
        hold.begin(at: 100)
        XCTAssertEqual(hold.advance(at: 103, inside: true), 1)
        XCTAssertEqual(hold.advance(at: 103, inside: true), 0)
        XCTAssertEqual(hold.advance(at: 106, inside: true), 0)
    }
}
