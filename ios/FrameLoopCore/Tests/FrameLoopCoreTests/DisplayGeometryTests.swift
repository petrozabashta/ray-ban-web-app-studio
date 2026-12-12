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

    func testTileSlicesOverlapWithoutGapsAndRespectTheTileLimit() throws {
        let slices = try XCTUnwrap(
            DisplayGeometry.tileSlices(
                length: 600,
                tileLength: 256,
                overlap: 16,
                maximumCount: 64
            )
        )

        XCTAssertEqual(slices.map(\.origin), [0, 240, 480])
        XCTAssertEqual(slices.map(\.validLength), [256, 256, 120])
        XCTAssertEqual(slices.map(\.discardLeading), [0, 8, 8])
        XCTAssertEqual(slices.map(\.discardTrailing), [8, 8, 0])
        XCTAssertNil(
            DisplayGeometry.tileSlices(
                length: 10_000,
                tileLength: 64,
                overlap: 16,
                maximumCount: 2
            )
        )
    }
}
