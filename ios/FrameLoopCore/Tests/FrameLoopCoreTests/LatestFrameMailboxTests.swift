import XCTest
@testable import FrameLoopCore

final class LatestFrameMailboxTests: XCTestCase {
    func testReplacesPendingFrameAndCountsDroppedFrames() async {
        let mailbox = LatestFrameMailbox<Int>()

        let firstSubmissionDropped = await mailbox.submit(1)
        let secondSubmissionDropped = await mailbox.submit(2)
        let thirdSubmissionDropped = await mailbox.submit(3)
        let latest = await mailbox.takeLatest()
        let snapshot = await mailbox.snapshot()

        XCTAssertFalse(firstSubmissionDropped)
        XCTAssertTrue(secondSubmissionDropped)
        XCTAssertTrue(thirdSubmissionDropped)
        XCTAssertEqual(latest, 3)
        XCTAssertEqual(snapshot, FrameMailboxSnapshot(hasPendingFrame: false, droppedFrames: 2))
    }

    func testClearRemovesPendingFrameWithoutResettingDropCount() async {
        let mailbox = LatestFrameMailbox<Int>()
        _ = await mailbox.submit(1)
        _ = await mailbox.submit(2)
        await mailbox.clear()

        let snapshot = await mailbox.snapshot()
        XCTAssertFalse(snapshot.hasPendingFrame)
        XCTAssertEqual(snapshot.droppedFrames, 1)
    }
}
