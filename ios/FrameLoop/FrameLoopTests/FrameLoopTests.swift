import FrameLoopCore
import XCTest

final class FrameLoopTests: XCTestCase {
    func testDisplayCanvasIsSquareAndMatchesPanelSize() {
        XCTAssertEqual(
            DisplayGeometry.displaySize,
            PixelSize(width: 600, height: 600)
        )
    }
}
