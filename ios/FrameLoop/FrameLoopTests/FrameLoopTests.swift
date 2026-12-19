import AVFoundation
import CoreVideo
import Foundation
import FrameLoopCore
import MWDATInputs
import XCTest
@testable import FrameLoop

final class FrameLoopTests: XCTestCase {
    @MainActor
    func testVideoAudioRequiresBluetoothA2DPOutput() {
        XCTAssertTrue(
            VideoAudioPlaybackController.hasBluetoothA2DPOutput([.bluetoothA2DP])
        )
        XCTAssertFalse(
            VideoAudioPlaybackController.hasBluetoothA2DPOutput([
                .builtInSpeaker,
                .bluetoothHFP,
            ])
        )
    }

    @MainActor
    func testDiagnosticExportIsBoundedAndOmitsVideoNamesAndFrames() throws {
        let metrics = FrameMetricsModel()
        metrics.beginBenchmarkRun(videoName: "do-not-export.mov")
        for sample in 0..<205 {
            metrics.recordDiagnosticSample(
                at: Date(timeIntervalSince1970: TimeInterval(sample))
            )
        }

        let json = try metrics.makeDiagnosticExport(
            datSDKVersion: "1.1.1",
            registrationCallbackReceived: false,
            connectionState: "Disconnected",
            cameraPermission: "Not checked",
            exportedAt: Date(timeIntervalSince1970: 1_000)
        )
        let report = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        )
        let samples = try XCTUnwrap(report["samples"] as? [[String: Any]])

        XCTAssertEqual(samples.count, 200)
        XCTAssertFalse(json.contains("do-not-export.mov"))
        XCTAssertFalse(json.contains("pixelBuffer"))
        XCTAssertFalse(json.contains("imageData"))
        XCTAssertEqual(report["datSDKVersion"] as? String, "1.1.1")
    }

    func testGlassesInputActionsMapNavigationAndSelect() {
        XCTAssertEqual(
            GlassesInputAction.action(
                for: .nav(direction: .up, source: .neuralBand, timestampMs: 1)
            ),
            .zoomIn
        )
        XCTAssertEqual(
            GlassesInputAction.action(
                for: .nav(direction: .down, source: .captouch, timestampMs: 2)
            ),
            .zoomOut
        )
        XCTAssertEqual(
            GlassesInputAction.action(
                for: .nav(direction: .left, source: .neuralBand, timestampMs: 3)
            ),
            .previousMode
        )
        XCTAssertEqual(
            GlassesInputAction.action(
                for: .nav(direction: .right, source: .neuralBand, timestampMs: 4)
            ),
            .nextMode
        )
        XCTAssertEqual(
            GlassesInputAction.action(
                for: .select(source: .captouch, timestampMs: 5)
            ),
            .freeze
        )
        XCTAssertNil(
            GlassesInputAction.action(
                for: .back(source: .captouch, timestampMs: 6)
            )
        )
    }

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

    func testChangeDetectorSkipsRepeatedFramesAndSendsChangedScene() throws {
        var detector = DisplayFrameChangeDetector()
        let darkImage = try makeSolidImage(gray: 0.1)
        let brightImage = try makeSolidImage(gray: 0.9)

        let first = try detector.compare(darkImage)
        XCTAssertFalse(first.isUnchanged)
        detector.recordBaseline(first)
        XCTAssertTrue(try detector.compare(darkImage).isUnchanged)
        let changed = try detector.compare(brightImage)
        XCTAssertFalse(changed.isUnchanged)
    }

    func testStaticSceneThrottleProcessesFirstAndEveryFifthUnchangedFrame() throws {
        var throttle = StaticSceneProcessingThrottle()
        let pixelBuffer = try makePatternedPixelBuffer(width: 160, height: 120)
        let decisions = try (1...7).map { sequence in
            try throttle.shouldProcess(
                CapturedFrame(
                    pixelBuffer: pixelBuffer,
                    sequence: UInt64(sequence),
                    receivedAtNanoseconds: UInt64(sequence),
                    decodeDurationNanoseconds: 0,
                    orientation: .up
                )
            )
        }

        XCTAssertEqual(decisions, [true, false, false, false, false, true, false])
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

    func testDisplayEffectsKeepOutputAt600Square() throws {
        let frame = CapturedFrame(
            pixelBuffer: try makePatternedPixelBuffer(width: 160, height: 120),
            sequence: 1,
            receivedAtNanoseconds: 1,
            decodeDurationNanoseconds: 0,
            orientation: .up
        )
        var settings = FrameProcessingSettings(layout: .roi)
        settings.displayProfile = .outdoor
        settings.brightness = 0.04
        settings.contrast = 1.25
        settings.blackBackgroundEdges = true
        settings.edgeBoost = 0.8
        let enhanced = try CoreImageFrameEnhancer().enhance(frame, settings: settings)
        let adapted = try CoreImageDisplayAdapter().adapt(enhanced, settings: settings)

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

    func testPipelineSkipsIdenticalDisplayFrames() async throws {
        let metrics = await MainActor.run { FrameMetricsModel() }
        let source = TestFrameSource()
        let sink = TestDisplaySink()
        let pipeline = FramePipeline(
            sink: sink,
            metrics: metrics,
            settings: FrameProcessingSettings(layout: .fullFrame)
        )
        try await pipeline.start(source: source)
        let pixelBuffer = try makePatternedPixelBuffer(width: 160, height: 120)
        let firstFrame = CapturedFrame(
            pixelBuffer: pixelBuffer,
            sequence: 1,
            receivedAtNanoseconds: 1,
            decodeDurationNanoseconds: 0,
            orientation: .up
        )
        await source.yield(firstFrame)

        for _ in 0..<100 {
            let sentFrameCount = await sink.sentFrameCount
            if sentFrameCount == 1 { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let firstSendCount = await sink.sentFrameCount
        XCTAssertEqual(firstSendCount, 1)

        await source.yield(
            CapturedFrame(
                pixelBuffer: pixelBuffer,
                sequence: 2,
                receivedAtNanoseconds: 2,
                decodeDurationNanoseconds: 0,
                orientation: .up
            )
        )
        for _ in 0..<100 {
            let skippedCount = await MainActor.run {
                metrics.unchangedFramesSkipped
            }
            if skippedCount == 1 {
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        let skippedFrames = await MainActor.run { metrics.unchangedFramesSkipped }
        let finalSendCount = await sink.sentFrameCount
        XCTAssertEqual(skippedFrames, 1)
        XCTAssertEqual(finalSendCount, 1)
        await pipeline.stop()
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

    private func makeSolidImage(gray: CGFloat) throws -> CGImage {
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: 64,
                height: 64,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.setFillColor(CGColor(gray: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        return try XCTUnwrap(context.makeImage())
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
