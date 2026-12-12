import XCTest
@testable import FrameLoopCore

final class SendPacerTests: XCTestCase {
    func testEnforcesMinimumIntervalAfterSendCompletion() {
        var pacer = SendPacer(minimumIntervalNanoseconds: 100, smoothingFactor: 1, safetyMultiplier: 1)

        XCTAssertEqual(pacer.delayNanoseconds(at: 0), 0)
        pacer.recordSendCompleted(durationNanoseconds: 20, completionTimeNanoseconds: 1_000)

        XCTAssertEqual(pacer.delayNanoseconds(at: 1_000), 100)
        XCTAssertEqual(pacer.delayNanoseconds(at: 1_100), 0)
    }

    func testIncreasesIntervalWhenSendTakesLongerThanMinimum() {
        var pacer = SendPacer(minimumIntervalNanoseconds: 100, smoothingFactor: 1, safetyMultiplier: 1.25)
        pacer.recordSendCompleted(durationNanoseconds: 200, completionTimeNanoseconds: 1_000)

        XCTAssertEqual(pacer.delayNanoseconds(at: 1_000), 250)
    }

    func testUpdatedMinimumIntervalAppliesToNextSend() {
        var pacer = SendPacer(minimumIntervalNanoseconds: 100, smoothingFactor: 1, safetyMultiplier: 1)
        pacer.updateMinimumIntervalNanoseconds(250)
        pacer.recordSendCompleted(durationNanoseconds: 20, completionTimeNanoseconds: 1_000)

        XCTAssertEqual(pacer.delayNanoseconds(at: 1_000), 250)
    }
}
