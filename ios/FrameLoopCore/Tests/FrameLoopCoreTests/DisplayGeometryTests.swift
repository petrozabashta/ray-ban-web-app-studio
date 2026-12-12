import XCTest
@testable import FrameLoopCore

final class DisplayGeometryTests: XCTestCase {
    func testPortraitHighFrameProducesCenteredSquareCropForDisplay() throws {
        let crop = try XCTUnwrap(
            DisplayGeometry.squareCrop(
                source: PixelSize(width: 720, height: 1_280),
                zoom: 1
            )
        )

        XCTAssertEqual(crop, PixelRect(x: 0, y: 280, width: 720, height: 720))
        XCTAssertEqual(DisplayGeometry.displaySize, PixelSize(width: 600, height: 600))
    }

    func testCropAtMaximumZoomRemainsInsideSourceAtEdgeROI() throws {
        let crop = try XCTUnwrap(
            DisplayGeometry.squareCrop(
                source: PixelSize(width: 720, height: 1_280),
                zoom: 10,
                center: NormalizedPoint(x: 0, y: 0)
            )
        )

        XCTAssertEqual(crop.x, 0)
        XCTAssertEqual(crop.y, 0)
        XCTAssertEqual(crop.width, 72)
        XCTAssertEqual(crop.height, 72)
    }

    func testMeaningfulZoomLimitUsesActualSourceAndTargetSizes() throws {
        let limit = try XCTUnwrap(
            DisplayGeometry.maximumDetailPreservingZoom(
                source: PixelSize(width: 720, height: 1_280)
            )
        )

        XCTAssertEqual(limit, 1.2, accuracy: 0.0001)
    }

    func testQuarterTurnSwapsPortraitDimensions() throws {
        let rotated = try XCTUnwrap(
            DisplayGeometry.orientedSize(
                PixelSize(width: 720, height: 1_280),
                orientation: .right
            )
        )

        XCTAssertEqual(rotated, PixelSize(width: 1_280, height: 720))
    }

    func testInvalidSizesAndNonFiniteZoomAreRejected() {
        XCTAssertFalse(PixelSize(width: 0, height: 720).isValid)
        XCTAssertNil(
            DisplayGeometry.squareCrop(
                source: PixelSize(width: 720, height: 1_280),
                zoom: .nan
            )
        )
    }
}
