import XCTest
@testable import FrameLoopCore

final class DATReconnectBackoffTests: XCTestCase {
    func testReconnectDelayDoublesAndStopsAfterMaximumAttempts() {
        let delays = (1...DATReconnectBackoff.maximumAttempts).compactMap {
            DATReconnectBackoff.delayNanoseconds(forAttempt: $0)
        }

        XCTAssertEqual(
            delays,
            [1, 2, 4, 8, 16].map { UInt64($0) * 1_000_000_000 }
        )
        XCTAssertNil(DATReconnectBackoff.delayNanoseconds(forAttempt: 0))
        XCTAssertNil(
            DATReconnectBackoff.delayNanoseconds(
                forAttempt: DATReconnectBackoff.maximumAttempts + 1
            )
        )
    }
}
