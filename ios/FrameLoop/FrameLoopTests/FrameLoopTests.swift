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

    func testReadingTextRendererCreates600SquareImage() throws {
        let image = try ReadingTextRenderer.render(["Test text"])
        XCTAssertEqual(image.width, 600)
        XCTAssertEqual(image.height, 600)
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

    func testBalancedEnhancerBoundsTemporalHistoryAndProducesValidFrames() throws {
        let enhancer = BalancedFrameEnhancer()
        var settings = FrameProcessingSettings(layout: .fullFrame)
        settings.mode = .balanced

        for sequence in 1...4 {
            let frame = CapturedFrame(
                pixelBuffer: try makePatternedPixelBuffer(width: 320, height: 240),
                sequence: UInt64(sequence),
                receivedAtNanoseconds: UInt64(sequence),
                decodeDurationNanoseconds: 0,
                orientation: .up
            )
            let result = try enhancer.enhance(frame, settings: settings)

            XCTAssertEqual(result.image.width, 320)
            XCTAssertEqual(result.image.height, 240)
            XCTAssertGreaterThan(result.enhancementDurationNanoseconds, 0)
        }
    }

    @MainActor
    func testBenchmarkReportExportsPerModeSimulatorAverages() throws {
        let metrics = FrameMetricsModel()
        metrics.beginBenchmarkRun(videoName: "scene.mp4")
        let frame = CapturedFrame(
            pixelBuffer: try makePixelBuffer(width: 320, height: 240),
            sequence: 1,
            receivedAtNanoseconds: 1,
            decodeDurationNanoseconds: 5_000_000,
            orientation: .up
        )
        let settings = FrameProcessingSettings(layout: .fullFrame)
        let enhanced = try CoreImageFrameEnhancer().enhance(frame, settings: settings)
        let displayFrame = try CoreImageDisplayAdapter().adapt(enhanced, settings: settings)
        metrics.recordProcessing(displayFrame, at: 2_000_000_000)
        metrics.recordSendCompleted(
            displayFrame,
            startedAt: 2_100_000_000,
            completedAt: 2_200_000_000
        )

        XCTAssertTrue(metrics.benchmarkMarkdown.contains("scene.mp4"))
        XCTAssertTrue(metrics.benchmarkMarkdown.contains("| Live | 1 / 1 |"))
        XCTAssertTrue(metrics.benchmarkMarkdown.contains("| 100.0 |"))
        XCTAssertTrue(metrics.hasBenchmarkMeasurements)

        metrics.clearBenchmark()
        XCTAssertFalse(metrics.hasBenchmarkMeasurements)
    }

    func testAutoROIDetectorReturnsNoCandidateForBlankFrame() throws {
        let frame = CapturedFrame(
            pixelBuffer: try makePixelBuffer(width: 160, height: 120),
            sequence: 1,
            receivedAtNanoseconds: 1,
            decodeDurationNanoseconds: 0,
            orientation: .up
        )

        XCTAssertNil(try AutoROIDetector.center(for: frame))
    }

    func testFrameSharpnessRanksPatternAboveBlankFrame() throws {
        let blankFrame = CapturedFrame(
            pixelBuffer: try makePixelBuffer(width: 160, height: 120),
            sequence: 1,
            receivedAtNanoseconds: 1,
            decodeDurationNanoseconds: 0,
            orientation: .up
        )
        let patternedFrame = CapturedFrame(
            pixelBuffer: try makePatternedPixelBuffer(width: 160, height: 120),
            sequence: 2,
            receivedAtNanoseconds: 2,
            decodeDurationNanoseconds: 0,
            orientation: .up
        )

        XCTAssertGreaterThan(
            try FrameSharpnessEstimator.score(of: patternedFrame),
            try FrameSharpnessEstimator.score(of: blankFrame)
        )
    }

    func testFreezeBestFrameStopsSourceAndSendsQualityPass() async throws {
        let metrics = await MainActor.run { FrameMetricsModel() }
        let source = TestFrameSource()
        let sink = TestDisplaySink()
        let pipeline = FramePipeline(
            sink: sink,
            metrics: metrics,
            settings: FrameProcessingSettings(layout: .fullFrame)
        )
        try await pipeline.start(source: source)
        let frame = CapturedFrame(
            pixelBuffer: try makePatternedPixelBuffer(width: 160, height: 120),
            sequence: 1,
            receivedAtNanoseconds: 1,
            decodeDurationNanoseconds: 0,
            orientation: .up
        )
        await source.yield(frame)

        for _ in 0..<100 {
            let hasProcessedFrame = await MainActor.run {
                metrics.latestCapturedFrame != nil && metrics.enhanceMilliseconds != nil
            }
            if hasProcessedFrame { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let hasProcessedFrame = await MainActor.run {
            metrics.latestCapturedFrame != nil && metrics.enhanceMilliseconds != nil
        }
        XCTAssertTrue(hasProcessedFrame)
        let sendCountBeforeFreeze = await sink.sentFrameCount

        await pipeline.freezeBestFrame()

        let sourceStopped = await source.isStopped
        let sendCountAfterFreeze = await sink.sentFrameCount
        let pipelineIsRunning = await MainActor.run { metrics.isRunning }
        XCTAssertTrue(sourceStopped)
        XCTAssertGreaterThan(sendCountAfterFreeze, sendCountBeforeFreeze)
        XCTAssertFalse(pipelineIsRunning)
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
        let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
            .assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                bytes[y * CVPixelBufferGetBytesPerRow(buffer) + x * 4 + 3] = 255
            }
        }

        return buffer
    }

    private func makePatternedPixelBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        let buffer = try makePixelBuffer(width: width, height: height)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
            .assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            for x in 0..<width {
                let value: UInt8 = ((x / 16 + y / 16) % 2 == 0) ? 0 : 255
                let offset = y * rowBytes + x * 4
                bytes[offset] = value
                bytes[offset + 1] = value
                bytes[offset + 2] = value
                bytes[offset + 3] = 255
            }
        }

        return buffer
    }
}

private actor TestFrameSource: GlassesSource {
    private var continuation: AsyncStream<SourceEvent>.Continuation?
    private(set) var isStopped = false

    func start() async throws -> AsyncStream<SourceEvent> {
        let (stream, continuation) = AsyncStream<SourceEvent>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        self.continuation = continuation
        isStopped = false
        return stream
    }

    func yield(_ frame: CapturedFrame) {
        continuation?.yield(.frame(frame))
    }

    func stop() async {
        isStopped = true
        continuation?.finish()
        continuation = nil
    }
}

private actor TestDisplaySink: GlassesDisplaySink {
    private var isRunning = false
    private(set) var sentFrameCount = 0

    func start() async throws {
        isRunning = true
    }

    func send(_ frame: DisplayFrame) async throws {
        guard isRunning else { throw FramePipelineError.sinkNotRunning }
        sentFrameCount += 1
    }

    func stop() async {
        isRunning = false
    }
}
