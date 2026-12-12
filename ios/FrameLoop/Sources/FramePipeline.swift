import CoreImage
import CoreVideo
import FrameLoopCore
import ImageIO
import Metal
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
    let image: CGImage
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

enum DisplayLayout: String, CaseIterable, Sendable, Equatable, Hashable {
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
    var sharpening: Double = 0.35
    var minimumSendIntervalNanoseconds: UInt64 = 100_000_000
}

enum FramePipelineError: LocalizedError {
    case invalidPixelBuffer
    case renderingFailed
    case sinkNotRunning
    case sourceAlreadyRunning

    var errorDescription: String? {
        switch self {
        case .invalidPixelBuffer:
            return String(localized: "Кадр не содержит корректный пиксельный буфер.")
        case .renderingFailed:
            return String(localized: "Не удалось подготовить изображение 600×600.")
        case .sinkNotRunning:
            return String(localized: "Приёмник изображения не запущен.")
        case .sourceAlreadyRunning:
            return String(localized: "Источник кадров уже запущен.")
        }
    }
}

private enum FrameImageGeometry {
    static func orientedImage(
        from pixelBuffer: CVPixelBuffer,
        orientation: FrameOrientation
    ) -> CIImage {
        let imageOrientation: CGImagePropertyOrientation = switch orientation {
        case .up: .up
        case .right: .right
        case .down: .down
        case .left: .left
        }
        let image = CIImage(cvPixelBuffer: pixelBuffer).oriented(imageOrientation)
        let extent = image.extent.integral
        return image.transformed(
            by: CGAffineTransform(
                translationX: -extent.minX,
                y: -extent.minY
            )
        )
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

final class CoreImageFrameEnhancer: FrameEnhancer, @unchecked Sendable {
    private let context = CoreImageFrameEnhancer.makeContext()

    func enhance(
        _ frame: CapturedFrame,
        settings: FrameProcessingSettings
    ) throws -> EnhancedFrame {
        let startedAt = DispatchTime.now().uptimeNanoseconds
        var image = FrameImageGeometry.orientedImage(
            from: frame.pixelBuffer,
            orientation: frame.orientation
        )
        let extent = image.extent.integral
        guard extent.width.isFinite,
              extent.height.isFinite,
              extent.width > 0,
              extent.height > 0
        else {
            throw FramePipelineError.invalidPixelBuffer
        }

        if settings.layout != .fullFrame {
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
            image = image.cropped(to: cropRect)
        }

        if settings.mode == .balanced {
            image = image.applyingFilter(
                "CINoiseReduction",
                parameters: [
                    "inputNoiseLevel": 0.02,
                    "inputSharpness": 0.4,
                ]
            )
        }

        let intensity = settings.sharpening.isFinite
            ? min(max(settings.sharpening, 0), 1)
            : 0.35
        if intensity > 0 {
            image = image.applyingFilter(
                "CIUnsharpMask",
                parameters: [
                    "inputRadius": 1.5,
                    "inputIntensity": intensity,
                ]
            )
        }

        let renderRect = image.extent.integral
        guard renderRect.width > 0,
              renderRect.height > 0,
              let cgImage = context.createCGImage(image, from: renderRect)
        else {
            throw FramePipelineError.renderingFailed
        }

        return EnhancedFrame(
            source: frame,
            image: cgImage,
            enhancementDurationNanoseconds: DispatchTime.now().uptimeNanoseconds - startedAt
        )
    }

    static func makeContext() -> CIContext {
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device)
        }
        return CIContext()
    }
}

final class CoreImageDisplayAdapter: DisplayAdapter, @unchecked Sendable {
    private let context = CoreImageFrameEnhancer.makeContext()

    func adapt(
        _ frame: EnhancedFrame,
        settings: FrameProcessingSettings
    ) throws -> DisplayFrame {
        let start = DispatchTime.now().uptimeNanoseconds
        let source = frame.source
        var image = CIImage(cgImage: frame.image)
        let targetSide = CGFloat(DisplayGeometry.displaySize.width)
        let targetRect = CGRect(x: 0, y: 0, width: targetSide, height: targetSide)

        switch settings.layout {
        case .fullFrame:
            image = Self.aspectFit(image, into: targetRect)
        case .roi, .pictureInPicture:
            image = Self.aspectFill(image, into: targetRect)
        }

        let brightness = settings.brightness.isFinite
            ? min(max(settings.brightness, -1), 1)
            : 0
        let contrast = settings.contrast.isFinite
            ? min(max(settings.contrast, 0), 4)
            : 1
        image = image.applyingFilter(
            "CIColorControls",
            parameters: [
                kCIInputBrightnessKey: brightness,
                kCIInputContrastKey: contrast,
                kCIInputSaturationKey: 1.0,
            ]
        )
        let background = CIImage(color: CIColor.black).cropped(to: targetRect)
        let output = image.composited(over: background).cropped(to: targetRect)
        let composedOutput: CIImage
        if settings.layout == .pictureInPicture {
            composedOutput = Self.addPictureInPicture(
                to: output,
                source: source,
                settings: settings,
                target: targetRect
            )
        } else {
            composedOutput = output
        }

        guard let cgImage = context.createCGImage(composedOutput, from: targetRect) else {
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

    private static func aspectFit(_ image: CIImage, into target: CGRect) -> CIImage {
        let extent = image.extent
        let scale = min(target.width / extent.width, target.height / extent.height)
        return scaleWithLanczos(image, scale: scale, into: target)
    }

    private static func aspectFill(_ image: CIImage, into target: CGRect) -> CIImage {
        let extent = image.extent
        let scale = max(target.width / extent.width, target.height / extent.height)
        return scaleWithLanczos(image, scale: scale, into: target)
    }

    private static func scaleWithLanczos(
        _ image: CIImage,
        scale: CGFloat,
        into target: CGRect
    ) -> CIImage {
        let scaledImage = image.applyingFilter(
            "CILanczosScaleTransform",
            parameters: [
                "inputScale": scale,
                "inputAspectRatio": 1.0,
            ]
        )
        return center(scaledImage, in: target)
    }

    private static func addPictureInPicture(
        to image: CIImage,
        source: CapturedFrame,
        settings: FrameProcessingSettings,
        target: CGRect
    ) -> CIImage {
        let original = FrameImageGeometry.orientedImage(
            from: source.pixelBuffer,
            orientation: source.orientation
        )
        let extent = original.extent.integral
        guard extent.width > 0, extent.height > 0,
              let crop = DisplayGeometry.squareCrop(
                source: PixelSize(width: Int(extent.width), height: Int(extent.height)),
                zoom: settings.zoom,
                center: settings.roiCenter
              )
        else {
            return image
        }

        let side: CGFloat = 142
        let margin: CGFloat = 14
        let mapRect = CGRect(
            x: target.maxX - side - margin,
            y: target.minY + margin,
            width: side,
            height: side
        )
        let scale = min(mapRect.width / extent.width, mapRect.height / extent.height)
        let mapSize = CGSize(width: extent.width * scale, height: extent.height * scale)
        let contentRect = CGRect(
            x: mapRect.midX - mapSize.width / 2,
            y: mapRect.midY - mapSize.height / 2,
            width: mapSize.width,
            height: mapSize.height
        )
        let mapBackground = CIImage(
            color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.88)
        ).cropped(to: mapRect)
        var map = scaleWithLanczos(original, scale: scale, into: mapRect)
            .cropped(to: mapRect)
            .composited(over: mapBackground)

        let roiRect = CGRect(
            x: contentRect.minX + CGFloat(crop.x) * scale,
            y: contentRect.maxY - CGFloat(crop.y + crop.height) * scale,
            width: CGFloat(crop.width) * scale,
            height: CGFloat(crop.height) * scale
        )
        let color = CIColor(red: 1, green: 0.85, blue: 0.1)
        let line: CGFloat = 2
        let borders = [
            CGRect(x: roiRect.minX, y: roiRect.minY, width: roiRect.width, height: line),
            CGRect(x: roiRect.minX, y: roiRect.maxY - line, width: roiRect.width, height: line),
            CGRect(x: roiRect.minX, y: roiRect.minY, width: line, height: roiRect.height),
            CGRect(x: roiRect.maxX - line, y: roiRect.minY, width: line, height: roiRect.height),
        ]
        for border in borders {
            map = CIImage(color: color).cropped(to: border).composited(over: map)
        }

        return map.composited(over: image).cropped(to: target)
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
    private(set) var status = String(localized: "Остановлено")
    private(set) var isRunning = false
    private(set) var receivedFrameCount: UInt64 = 0
    private(set) var effectiveMode: EnhancementMode = .live
    private(set) var isModeThrottled = false
    private(set) var qualityFallbackActive = false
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
        receivedFrameCount = 0
        lastError = nil
        status = String(localized: "Запуск…")
        isRunning = false
    }

    func recordInput(_ frame: CapturedFrame) {
        let frameCount: UInt64
        if let lastInputSequence {
            guard frame.sequence > lastInputSequence else { return }
            frameCount = frame.sequence - lastInputSequence
            droppedFrames &+= frameCount - 1
        } else {
            frameCount = frame.sequence
            droppedFrames &+= frameCount - 1
        }
        receivedFrameCount &+= frameCount
        inputFPS = inputRate.record(
            frameCount: frameCount,
            at: frame.receivedAtNanoseconds
        )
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
        status = String(localized: "send() завершён; физический показ кадра не подтверждён")
    }

    func recordSendFailure(
        _ message: String,
        startedAt: UInt64? = nil,
        completedAt: UInt64? = nil
    ) {
        lastError = message
        endToEndMilliseconds = nil
        if let startedAt, let completedAt, completedAt >= startedAt {
            sendMilliseconds = Double(completedAt - startedAt) / 1_000_000
        }
        status = String(localized: "Ошибка отправки кадра")
    }

    func recordProcessingFailure(_ message: String) {
        lastError = message
        status = String(localized: "Ошибка обработки кадра")
    }

    func recordSourceFailure(_ message: String) {
        lastError = message
        status = String(localized: "Ошибка источника видео")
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

    func updateEffectiveMode(
        _ mode: EnhancementMode,
        throttled: Bool,
        qualityFallback: Bool
    ) {
        effectiveMode = mode
        isModeThrottled = throttled
        qualityFallbackActive = qualityFallback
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

    func updateMinimumInterval(_ interval: UInt64) {
        pacer.updateMinimumIntervalNanoseconds(interval)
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
        enhancer: any FrameEnhancer = CoreImageFrameEnhancer(),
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
        await metrics.setStatus(String(localized: "Источник запущен"), isRunning: true)
        sourceTask = Task { [weak self] in
            for await event in events {
                guard !Task.isCancelled else { break }
                await self?.consume(event)
            }
            await self?.inputDidFinish()
        }
    }

    func updateSettings(_ settings: FrameProcessingSettings) async {
        self.settings = settings
        await sender.updateMinimumInterval(settings.minimumSendIntervalNanoseconds)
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
        await metrics.setStatus(String(localized: "Остановлено"), isRunning: false)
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
        await metrics.setStatus(String(localized: "Видео завершено"), isRunning: false)
    }
}
