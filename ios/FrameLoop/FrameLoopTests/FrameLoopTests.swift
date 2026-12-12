import CoreVideo
import FrameLoopCore
import XCTest
@testable import FrameLoop

final class FrameLoopTests: XCTestCase {
    func testDisplayCanvasIsSquareAndMatchesPanelSize() {
        XCTAssertEqual(
            DisplayGeometry.displaySize,
            PixelSize(width: 600, height: 600)
        )
    }

    func testPortraitFrameIsOrientedAndAdaptedToDisplaySize() throws {
        let frame = CapturedFrame(
            pixelBuffer: try makePixelBuffer(width: 720, height: 1_280),
            sequence: 1,
            receivedAtNanoseconds: 1,
            decodeDurationNanoseconds: 0,
            orientation: .right
        )
        let settings = FrameProcessingSettings(layout: .fullFrame)
        let enhanced = try CoreImageFrameEnhancer().enhance(frame, settings: settings)
        let adapted = try CoreImageDisplayAdapter().adapt(enhanced, settings: settings)

        XCTAssertEqual(enhanced.image.width, 1_280)
        XCTAssertEqual(enhanced.image.height, 720)
        XCTAssertEqual(adapted.image.cgImage?.width, 600)
        XCTAssertEqual(adapted.image.cgImage?.height, 600)
    }

    func testEnhancerRejectsNonFiniteZoomForROI() throws {
        let frame = CapturedFrame(
            pixelBuffer: try makePixelBuffer(width: 720, height: 1_280),
            sequence: 1,
            receivedAtNanoseconds: 1,
            decodeDurationNanoseconds: 0,
            orientation: .up
        )
        var settings = FrameProcessingSettings(layout: .roi)
        settings.zoom = .nan

        XCTAssertThrowsError(try CoreImageFrameEnhancer().enhance(frame, settings: settings))
    }

    func testQualityEnhancerFallsBackWhenModelIsNotBundled() throws {
        let frame = CapturedFrame(
            pixelBuffer: try makePixelBuffer(width: 720, height: 1_280),
            sequence: 1,
            receivedAtNanoseconds: 1,
            decodeDurationNanoseconds: 0,
            orientation: .up
        )
        var settings = FrameProcessingSettings(layout: .roi)
        settings.requestedMode = .quality
        settings.mode = .balanced

        let enhanced = try CoreMLSuperResolutionEnhancer(
            bundle: Bundle(for: FrameLoopTests.self)
        ).enhance(frame, settings: settings)

        XCTAssertTrue(enhanced.qualityFallbackActive)
        XCTAssertNotNil(enhanced.qualityFallbackMessage)
        XCTAssertGreaterThan(enhanced.image.width, 0)
        XCTAssertGreaterThan(enhanced.image.height, 0)
    }

    private func makePixelBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attributes = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ] as CFDictionary
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes,
            &pixelBuffer
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let buffer = try XCTUnwrap(pixelBuffer)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let byteCount = CVPixelBufferGetBytesPerRow(buffer) * height
        CVPixelBufferGetBaseAddress(buffer)?.initializeMemory(
            as: UInt8.self,
            repeating: 0,
            count: byteCount
        )
        return buffer
    }
}
