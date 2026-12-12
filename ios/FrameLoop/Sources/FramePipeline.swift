import CoreImage
import CoreVideo
import FrameLoopCore
import ImageIO
import Observation
import UIKit

struct CapturedFrame: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
    let sequence: UInt64
    let receivedAtNanoseconds: UInt64
    let decodeDurationNanoseconds: UInt64
    let orientation: FrameOrientation
}

enum SourceEvent: Sendable {
    case frame(CapturedFrame)
    case failure(String)
}

struct EnhancedFrame: @unchecked Sendable {
    let source: CapturedFrame
    let pixelBuffer: CVPixelBuffer
    let enhancementDurationNanoseconds: UInt64
}

struct DisplayFrame: @unchecked Sendable {
    let image: UIImage
    let sequence: UInt64
    let receivedAtNanoseconds: UInt64
    let decodeDurationNanoseconds: UInt64
    let enhancementDurationNanoseconds: UInt64
    let adaptationDurationNanoseconds: UInt64
}

enum EnhancementMode: String, CaseIterable, Sendable {
    case live
    case balanced
    case quality
    case automatic
}

enum DisplayLayout: String, CaseIterable, Sendable {
    case fullFrame
    case roi
    case pictureInPicture
}

struct FrameProcessingSettings: Sendable {
    var zoom: Double = 1
    var roiCenter: NormalizedPoint = .center
    var mode: EnhancementMode = .live
    var layout: DisplayLayout = .fullFrame
    var brightness: Double = 0
    var contrast: Double = 1
    var minimumSendIntervalNanoseconds: UInt64 = 100_000_000
}

enum FramePipelineError: LocalizedError {
    case invalidPixelBuffer
    case renderingFailed
    case sinkNotRunning

    var errorDescription: String? {
        switch self {
        case .invalidPixelBuffer:
            return "Кадр не содержит корректный пиксельный буфер."
        case .renderingFailed:
            return "Не удалось подготовить изображение 600×600."
        case .sinkNotRunning:
            return "Приёмник изображения не запущен."
        }
    }
}

protocol GlassesSource: Sendable {
    func start() async throws -> AsyncStream<SourceEvent>
    func stop() async
}

protocol FrameEnhancer: Sendable {
    func enhance(
        _ frame: CapturedFrame,
        settings: FrameProcessingSettings
    ) throws -> EnhancedFrame
}

protocol DisplayAdapter: Sendable {
    func adapt(
        _ frame: EnhancedFrame,
        settings: FrameProcessingSettings
    ) throws -> DisplayFrame
}

protocol GlassesDisplaySink: Sendable {
    func start() async throws
    func send(_ frame: DisplayFrame) async throws
    func stop() async
}

struct PassthroughFrameEnhancer: FrameEnhancer {
    func enhance(
        _ frame: CapturedFrame,
        settings: FrameProcessingSettings
    ) throws -> EnhancedFrame {
        EnhancedFrame(
            source: frame,
            pixelBuffer: frame.pixelBuffer,
            enhancementDurationNanoseconds: 0
        )
    }
}

final class CoreImageDisplayAdapter: DisplayAdapter, @unchecked Sendable {
    private let context = CIContext()

    func adapt(
        _ frame: EnhancedFrame,
        settings: FrameProcessingSettings
    ) throws -> DisplayFrame {
        let start = DispatchTime.now().uptimeNanoseconds
        let source = frame.source
        var image = CIImage(cvPixelBuffer: frame.pixelBuffer)
            .oriented(Self.imageOrientation(for: source.orientation))

        let initialExtent = image.extent.integral
        guard initialExtent.width.isFinite,
              initialExtent.height.isFinite,
              initialExtent.width > 0,
              initialExtent.height > 0
        else {
            throw FramePipelineError.invalidPixelBuffer
        }
        image = image.transformed(
            by: CGAffineTransform(
                translationX: -initialExtent.minX,
                y: -initialExtent.minY
            )
        )

        let targetSide = CGFloat(DisplayGeometry.displaySize.width)
        let targetRect = CGRect(x: 0, y: 0, width: targetSide, height: targetSide)

        switch settings.layout {
        case .fullFrame:
            image = Self.aspectFit(image, into: targetRect)
        case .roi, .pictureInPicture:
            let extent = image.extent.integral
            guard let crop = DisplayGeometry.squareCrop(
                source: PixelSize(width: Int(extent.width), height: Int(extent.height)),
                zoom: settings.zoom,
                center: settings.roiCenter
            ) else {
                throw FramePipelineError.invalidPixelBuffer
            }
            let cropRect = CGRect(
                x: CGFloat(crop.x),
                y: extent.height - CGFloat(crop.y) - CGFloat(crop.height),
                width: CGFloat(crop.width),
                height: CGFloat(crop.height)
            )
            image = Self.aspectFill(image.cropped(to: cropRect), into: targetRect)
        }

        image = image.applyingFilter(
            "CIColorControls",
            parameters: [
                kCIInputBrightnessKey: settings.brightness,
                kCIInputContrastKey: settings.contrast,
                kCIInputSaturationKey: 1.0,
            ]
        )
        let background = CIImage(color: CIColor.black).cropped(to: targetRect)
        let output = image.composited(over: background).cropped(to: targetRect)

        guard let cgImage = context.createCGImage(output, from: targetRect) else {
            throw FramePipelineError.renderingFailed
        }

        return DisplayFrame(
            image: UIImage(cgImage: cgImage, scale: 1, orientation: .up),
            sequence: source.sequence,
            receivedAtNanoseconds: source.receivedAtNanoseconds,
            decodeDurationNanoseconds: source.decodeDurationNanoseconds,
            enhancementDurationNanoseconds: frame.enhancementDurationNanoseconds,
            adaptationDurationNanoseconds: DispatchTime.now().uptimeNanoseconds - start
        )
    }

    private static func imageOrientation(
        for orientation: FrameOrientation
    ) -> CGImagePropertyOrientation {
        return switch orientation {
        case .up: .up
        case .right: .right
        case .down: .down
        case .left: .left
        }
    }

    private static func aspectFit(_ image: CIImage, into target: CGRect) -> CIImage {
        let extent = image.extent
        let scale = min(target.width / extent.width, target.height / extent.height)
        return center(
            image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
            in: target
        )
    }

    private static func aspectFill(_ image: CIImage, into target: CGRect) -> CIImage {
        let extent = image.extent
        let scale = max(target.width / extent.width, target.height / extent.height)
        return center(
            image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
            in: target
        )
    }

    private static func center(_ image: CIImage, in target: CGRect) -> CIImage {
        let extent = image.extent
        return image.transformed(
            by: CGAffineTransform(
                translationX: target.midX - extent.midX,
                y: target.midY - extent.midY
            )
        )
    }
}

@Observable
@MainActor
final class FrameMetricsModel {
    private(set) var status = "Остановлено"
    private(set) var isRunning = false
    private(set) var inputFPS: Double?
    private(set) var processingFPS: Double?
    private(set) var completedSendFPS: Double?
    private(set) var decodeMilliseconds: Double?
    private(set) var enhanceMilliseconds: Double?
    private(set) var adaptMilliseconds: Double?
    private(set) var sendMilliseconds: Double?
    private(set) var endToEndMilliseconds: Double?
    private(set) var droppedFrames: UInt64 = 0
    private(set) var thermalState = "—"
    private(set) var batteryPercent: Int?
    private(set) var lastError: String?

    private var inputRate = FrameRateMeter()
    private var processingRate = FrameRateMeter()
    private var sendRate = FrameRateMeter()
    private var lastInputSequence: UInt64?
    private var reportedSendDrops: UInt64 = 0

    func reset() {
        inputRate = FrameRateMeter()
        processingRate = FrameRateMeter()
        sendRate = FrameRateMeter()
        lastInputSequence = nil
        reportedSendDrops = 0
        inputFPS = nil
        processingFPS = nil
        completedSendFPS = nil
        decodeMilliseconds = nil
        enhanceMilliseconds = nil
        adaptMilliseconds = nil
        sendMilliseconds = nil
        endToEndMilliseconds = nil
        droppedFrames = 0
        lastError = nil
        status = "Запуск…"
        isRunning = false
    }

    func recordInput(_ frame: CapturedFrame) {
        if let lastInputSequence, frame.sequence > lastInputSequence {
            let frameCount = frame.sequence - lastInputSequence
            droppedFrames &+= frameCount - 1
            inputFPS = inputRate.record(
                frameCount: frameCount,
                at: frame.receivedAtNanoseconds
            )
        }
        lastInputSequence = frame.sequence
        decodeMilliseconds = Double(frame.decodeDurationNanoseconds) / 1_000_000
    }

    func recordProcessing(_ frame: DisplayFrame, at timestamp: UInt64) {
        processingFPS = processingRate.record(frameCount: 1, at: timestamp)
        enhanceMilliseconds =
            Double(frame.enhancementDurationNanoseconds) / 1_000_000
        adaptMilliseconds =
            Double(frame.adaptationDurationNanoseconds) / 1_000_000
    }

    func recordSendCompleted(
        _ frame: DisplayFrame,
        startedAt: UInt64,
        completedAt: UInt64
    ) {
        let duration = completedAt >= startedAt ? completedAt - startedAt : 0
        sendMilliseconds = Double(duration) / 1_000_000
        endToEndMilliseconds = completedAt >= frame.receivedAtNanoseconds
            ? Double(completedAt - frame.receivedAtNanoseconds) / 1_000_000
            : nil
        completedSendFPS = sendRate.record(frameCount: 1, at: completedAt)
        status = "send() завершён; физический показ кадра не подтверждён"
    }

    func recordSendFailure(
        _ message: String,
        startedAt: UInt64? = nil,
        completedAt: UInt64? = nil
    ) {
        lastError = message
        if let startedAt, let completedAt, completedAt >= startedAt {
            sendMilliseconds = Double(completedAt - startedAt) / 1_000_000
        }
        status = "Ошибка отправки кадра"
    }

    func recordProcessingFailure(_ message: String) {
        lastError = message
        status = "Ошибка обработки кадра"
    }

    func recordSourceFailure(_ message: String) {
        lastError = message
        status = "Ошибка источника видео"
    }

    func recordSendQueueDrops(_ total: UInt64) {
        guard total > reportedSendDrops else { return }
        droppedFrames &+= total - reportedSendDrops
        reportedSendDrops = total
    }

    func setStatus(_ status: String, isRunning: Bool? = nil) {
        self.status = status
        if let isRunning {
            self.isRunning = isRunning
        }
    }

    func updateDeviceState(thermalState: String, batteryPercent: Int?) {
        self.thermalState = thermalState
        self.batteryPercent = batteryPercent
    }
}

actor DisplayFrameSender {
    private let sink: any GlassesDisplaySink
    private let metrics: FrameMetricsModel
    private let gate = LatestSendGate<DisplayFrame>()
    private var pacer: SendPacer
    private var isRunning = false
    private var drainTask: Task<Void, Never>?
    private var reportedDropCount: UInt64 = 0

    init(
        sink: any GlassesDisplaySink,
        metrics: FrameMetricsModel,
        minimumIntervalNanoseconds: UInt64
    ) {
        self.sink = sink
        self.metrics = metrics
        pacer = SendPacer(minimumIntervalNanoseconds: minimumIntervalNanoseconds)
    }

    func start() async throws {
        try await sink.start()
        isRunning = true
    }

    func submit(_ frame: DisplayFrame) async {
        guard isRunning else {
            await metrics.recordSendFailure(FramePipelineError.sinkNotRunning.localizedDescription)
            return
        }

        let admission = await gate.enqueue(frame)
        if case .sendNow(let firstFrame) = admission {
            drainTask = Task { await self.drain(startingWith: firstFrame) }
        }
        await reportDropCount()
    }

    func finishInput() async {
        guard isRunning else { return }
        if let drainTask {
            await drainTask.value
        }
        isRunning = false
        await sink.stop()
    }

    func stop() async {
        isRunning = false
        drainTask?.cancel()
        if let drainTask {
            await drainTask.value
        }
        await gate.discardPendingFrame()
        let snapshot = await gate.snapshot()
        if snapshot.isSending {
            _ = await gate.completeCurrentSend()
        }
        await reportDropCount()
        await sink.stop()
    }

    private func drain(startingWith firstFrame: DisplayFrame) async {
        defer { drainTask = nil }
        var nextFrame: DisplayFrame? = firstFrame

        while isRunning, let frame = nextFrame {
            let delay = pacer.delayNanoseconds(
                at: DispatchTime.now().uptimeNanoseconds
            )
            if delay > 0 {
                do {
                    try await Task.sleep(nanoseconds: delay)
                } catch {
                    await gate.discardPendingFrame()
                    _ = await gate.completeCurrentSend()
                    await reportDropCount()
                    return
                }
            }

            guard isRunning else {
                await gate.discardPendingFrame()
                _ = await gate.completeCurrentSend()
                await reportDropCount()
                return
            }

            let startedAt = DispatchTime.now().uptimeNanoseconds
            do {
                try await sink.send(frame)
                let completedAt = DispatchTime.now().uptimeNanoseconds
                pacer.recordSendCompleted(
                    durationNanoseconds: completedAt - startedAt,
                    completionTimeNanoseconds: completedAt
                )
                await metrics.recordSendCompleted(
                    frame,
                    startedAt: startedAt,
                    completedAt: completedAt
                )
            } catch {
                let completedAt = DispatchTime.now().uptimeNanoseconds
                pacer.recordSendCompleted(
                    durationNanoseconds: completedAt - startedAt,
                    completionTimeNanoseconds: completedAt
                )
                await metrics.recordSendFailure(
                    error.localizedDescription,
                    startedAt: startedAt,
                    completedAt: completedAt
                )
            }

            guard isRunning else {
                await gate.discardPendingFrame()
                _ = await gate.completeCurrentSend()
                await reportDropCount()
                return
            }
            nextFrame = await gate.completeCurrentSend()
        }
    }

    private func reportDropCount() async {
        let total = await gate.snapshot().droppedFrames
        guard total > reportedDropCount else { return }
        await metrics.recordSendQueueDrops(total)
        reportedDropCount = total
    }
}

actor FramePipeline {
    private let enhancer: any FrameEnhancer
    private let adapter: any DisplayAdapter
    private let sender: DisplayFrameSender
    private let metrics: FrameMetricsModel
    private var settings: FrameProcessingSettings
    private var source: (any GlassesSource)?
    private var sourceTask: Task<Void, Never>?
    private var isRunning = false

    init(
        sink: any GlassesDisplaySink,
        metrics: FrameMetricsModel,
        settings: FrameProcessingSettings = FrameProcessingSettings(),
        enhancer: any FrameEnhancer = PassthroughFrameEnhancer(),
        adapter: any DisplayAdapter = CoreImageDisplayAdapter()
    ) {
        self.enhancer = enhancer
        self.adapter = adapter
        self.metrics = metrics
        self.settings = settings
        sender = DisplayFrameSender(
            sink: sink,
            metrics: metrics,
            minimumIntervalNanoseconds: settings.minimumSendIntervalNanoseconds
        )
    }

    func start(source: any GlassesSource) async throws {
        guard !isRunning else { return }
        await metrics.reset()
        let events = try await source.start()
        do {
            try await sender.start()
        } catch {
            await source.stop()
            throw error
        }

        self.source = source
        isRunning = true
        await metrics.setStatus("Источник запущен", isRunning: true)
        sourceTask = Task { [weak self] in
            for await event in events {
                guard !Task.isCancelled else { break }
                await self?.consume(event)
            }
            await self?.inputDidFinish()
        }
    }

    func updateSettings(_ settings: FrameProcessingSettings) {
        self.settings = settings
    }

    func stop() async {
        guard isRunning else { return }
        isRunning = false
        sourceTask?.cancel()
        await source?.stop()
        if let sourceTask {
            await sourceTask.value
        }
        sourceTask = nil
        source = nil
        await sender.stop()
        await metrics.setStatus("Остановлено", isRunning: false)
    }

    private func consume(_ event: SourceEvent) async {
        guard isRunning else { return }
        switch event {
        case .failure(let message):
            await metrics.recordSourceFailure(message)
        case .frame(let frame):
            await metrics.recordInput(frame)
            do {
                let enhanced = try enhancer.enhance(frame, settings: settings)
                let output = try adapter.adapt(enhanced, settings: settings)
                await metrics.recordProcessing(
                    output,
                    at: DispatchTime.now().uptimeNanoseconds
                )
                await sender.submit(output)
            } catch {
                await metrics.recordProcessingFailure(error.localizedDescription)
            }
        }
    }

    private func inputDidFinish() async {
        guard isRunning else { return }
        await sender.finishInput()
        guard isRunning else { return }
        isRunning = false
        sourceTask = nil
        source = nil
        await metrics.setStatus("Видео завершено", isRunning: false)
    }
}
