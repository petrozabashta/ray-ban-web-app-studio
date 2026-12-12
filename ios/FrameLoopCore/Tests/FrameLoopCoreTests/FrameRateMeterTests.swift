import XCTest
@testable import FrameLoopCore

final class FrameRateMeterTests: XCTestCase {
    func testUsesSkippedSequenceFramesWhenEstimatingInputRate() {
        var meter = FrameRateMeter(smoothingFactor: 1)

        XCTAssertNil(meter.record(frameCount: 1, at: 1_000_000_000))
        let fps = meter.record(frameCount: 3, at: 1_100_000_000)

        XCTAssertEqual(fps ?? 0, 30, accuracy: 0.0001)
    }
}
