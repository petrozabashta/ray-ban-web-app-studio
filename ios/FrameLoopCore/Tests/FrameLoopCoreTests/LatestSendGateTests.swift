import XCTest
@testable import FrameLoopCore

final class LatestSendGateTests: XCTestCase {
    func testOnlyOneSendRunsAndIntermediatePendingFramesAreDropped() async {
        let gate = LatestSendGate<Int>()

        let first = await gate.enqueue(1)
        let second = await gate.enqueue(2)
        let third = await gate.enqueue(3)
        let snapshot = await gate.snapshot()
        let nextFrame = await gate.completeCurrentSend()
        let finished = await gate.completeCurrentSend()

        guard case .sendNow(1) = first else {
            return XCTFail("The first frame should be admitted for sending.")
        }
        guard case .queued = second, case .queued = third else {
            return XCTFail("Frames submitted during a send must be queued.")
        }
        XCTAssertTrue(snapshot.isSending)
        XCTAssertTrue(snapshot.hasPendingFrame)
        XCTAssertEqual(snapshot.droppedFrames, 1)
        XCTAssertEqual(nextFrame, 3)
        XCTAssertNil(finished)
    }

    func testDiscardingPendingFrameKeepsCurrentSendActive() async {
        let gate = LatestSendGate<Int>()

        guard case .sendNow(1) = await gate.enqueue(1) else {
            return XCTFail("The first frame should be admitted for sending.")
        }
        _ = await gate.enqueue(2)
        await gate.discardPendingFrame()

        let snapshot = await gate.snapshot()
        XCTAssertTrue(snapshot.isSending)
        XCTAssertFalse(snapshot.hasPendingFrame)
        XCTAssertEqual(snapshot.droppedFrames, 1)
        let finished = await gate.completeCurrentSend()
        XCTAssertNil(finished)
    }
}
