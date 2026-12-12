import CoreImage
import CoreFoundation
import CoreML
import CoreText
import CoreVideo
import Foundation
import FrameLoopCore
import ImageIO
import Metal
import Observation
import UIKit
import Vision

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
    let qualityFallbackActive: Bool
    let qualityFallbackMessage: String?
}

struct DisplayFrame: @unchecked Sendable {
    let image: UIImage
    let enhancementMode: EnhancementMode
    let sequence: UInt64
    let skipUnchangedFrames: Bool
    let receivedAtNanoseconds: UInt64
    let decodeDurationNanoseconds: UInt64
    let enhancementDurationNanoseconds: UInt64
    let adaptationDurationNanoseconds: UInt64
    let qualityFallbackActive: Bool
    let qualityFallbackMessage: String?
}

enum DisplayLayout: String, CaseIterable, Sendable, Equatable, Hashable {
    case fullFrame
    case roi
    case pictureInPicture
}

enum DisplayProfile: String, CaseIterable, Sendable, Equatable, Hashable {
    case indoor
    case outdoor
    case highContrast
    case custom
}

struct FrameProcessingSettings: Sendable {
    var zoom: Double = 1
    var roiCenter: FrameLoopCore.NormalizedPoint = .center
    var requestedMode: EnhancementMode = .live
    var mode: EnhancementMode = .live
    var layout: DisplayLayout = .fullFrame
    var readingMode = false
    var displayProfile: DisplayProfile = .indoor
    var brightness: Double = 0
    var contrast: Double = 1
    var sharpening: Double = 0.35
    var edgeBoost: Double = 0
    var blackBackgroundEdges = false
    var monochrome = false
    var skipUnchangedFrames = true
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

enum AutoROIDetector {
    static func center(for frame: CapturedFrame) throws -> FrameLoopCore.NormalizedPoint? {
        let image = FrameImageGeometry.orientedImage(
            from: frame.pixelBuffer,
            orientation: frame.orientation
        )
        let extent = image.extent.integral
        guard extent.width > 0,
              extent.height > 0,
              let cgImage = CoreImageFrameEnhancer.makeContext().createCGImage(image, from: extent)
        else {
            throw FramePipelineError.invalidPixelBuffer
        }

        let faceRequest = VNDetectFaceRectanglesRequest()
        let textRequest = VNRecognizeTextRequest()
        textRequest.recognitionLevel = .accurate
        textRequest.usesLanguageCorrection = false
        let supportedLanguages = try textRequest.supportedRecognitionLanguages()
        let preferredLanguages = ["en-US", "de-DE", "ru-RU"].filter {
            supportedLanguages.contains($0)
        }
        if !preferredLanguages.isEmpty {
            textRequest.recognitionLanguages = preferredLanguages
        }
        try VNImageRequestHandler(cgImage: cgImage).perform([faceRequest, textRequest])

        var candidates: [(box: CGRect, score: Double)] = []
        for face in faceRequest.results ?? [] {
            let box = face.boundingBox
            candidates.append((box, Double(face.confidence) * box.width * box.height * 2))
        }
        for text in textRequest.results ?? [] {
            guard let recognition = text.topCandidates(1).first else { continue }
            let box = text.boundingBox
            candidates.append((box, Double(recognition.confidence) * box.width * box.height))
        }
        guard let best = candidates.max(by: { $0.score < $1.score }) else {
            return nil
        }
        return FrameLoopCore.NormalizedPoint(
            x: min(max(best.box.midX, 0), 1),
            y: min(max(best.box.midY, 0), 1)
        )
    }
}

enum FrameSharpnessEstimator {
    static func score(of frame: CapturedFrame) throws -> Double {
        let image = FrameImageGeometry.orientedImage(
            from: frame.pixelBuffer,
            orientation: frame.orientation
        )
        return try score(
            of: image,
            using: CoreImageFrameEnhancer.makeContext()
        )
    }

    static func score(of image: CIImage, using context: CIContext) throws -> Double {
        let extent = image.extent.integral
        let edgeAverage = image
            .applyingFilter("CIEdges", parameters: ["inputIntensity": 1.0])
            .applyingFilter(
                "CIAreaAverage",
                parameters: [kCIInputExtentKey: CIVector(cgRect: extent)]
            )
        let pixelRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard let pixel = context.createCGImage(edgeAverage, from: pixelRect),
              let data = pixel.dataProvider?.data,
              CFDataGetLength(data) >= 3,
              let bytes = CFDataGetBytePtr(data)
        else {
            throw FramePipelineError.renderingFailed
        }

        let score = (Double(bytes[0]) + Double(bytes[1]) + Double(bytes[2])) / (3 * 255)
        guard score.isFinite else {
            throw FramePipelineError.renderingFailed
        }
        return score
    }
}

enum ReadingTextRecognizer {
    static func recognize(_ image: CGImage) throws -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.012
        let supportedLanguages = try request.supportedRecognitionLanguages()
        let preferredLanguages = ["en-US", "de-DE", "ru-RU"].filter {
            supportedLanguages.contains($0)
        }
        if !preferredLanguages.isEmpty {
            request.recognitionLanguages = preferredLanguages
        }
        try VNImageRequestHandler(cgImage: image).perform([request])

        return (request.results ?? [])
            .sorted {
                if abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.015 {
                    return $0.boundingBox.midY > $1.boundingBox.midY
                }
                return $0.boundingBox.minX < $1.boundingBox.minX
            }
            .compactMap { $0.topCandidates(1).first?.string }
    }
}

enum ReadingTextRenderer {
    static let canvasSize = PixelSize(width: 600, height: 600)

    static func render(_ lines: [String]) throws -> CGImage {
        let text = lines.isEmpty
            ? String(localized: "No readable text found.")
            : lines.joined(separator: "\n")
        guard let context = CGContext(
            data: nil,
            width: canvasSize.width,
            height: canvasSize.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw FramePipelineError.renderingFailed
        }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(origin: .zero, size: CGSize(width: 600, height: 600)))

        let textRect = CGRect(x: 36, y: 36, width: 528, height: 528)
        let fontSize = fittedFontSize(for: text, in: textRect.size)
        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, fontSize, nil)
        let attributedText = NSAttributedString(
            string: text,
            attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                    CGColor(red: 1, green: 1, blue: 1, alpha: 1),
            ]
        )
        let framesetter = CTFramesetterCreateWithAttributedString(attributedText)
        let path = CGMutablePath()
        path.addRect(textRect)
        let frame = CTFramesetterCreateFrame(
            framesetter,
            CFRange(location: 0, length: attributedText.length),
            path,
            nil
        )
        context.saveGState()
        context.translateBy(x: 0, y: CGFloat(canvasSize.height))
        context.scaleBy(x: 1, y: -1)
        CTFrameDraw(frame, context)
        context.restoreGState()
        guard let image = context.makeImage() else {
            throw FramePipelineError.renderingFailed
        }
        return image
    }

    private static func fittedFontSize(for text: String, in size: CGSize) -> CGFloat {
        var fontSize: CGFloat = 30
        while fontSize > 16 {
            let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, fontSize, nil)
            let attributedText = NSAttributedString(
                string: text,
                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
            )
            let framesetter = CTFramesetterCreateWithAttributedString(attributedText)
            let suggestedSize = CTFramesetterSuggestFrameSizeWithConstraints(
                framesetter,
                CFRange(location: 0, length: attributedText.length),
                nil,
                CGSize(width: size.width, height: .greatestFiniteMagnitude),
                nil
            )
            if suggestedSize.height <= size.height {
                break
            }
            fontSize -= 2
        }
        return fontSize
    }
}

struct DisplayFrameChangeDetector {
    struct Comparison {
        fileprivate let signature: [UInt8]
        let isUnchanged: Bool
    }

    static let sampleSize = 16
    private static let maximumUnchangedMeanSquaredError = 0.0025
    private var lastSentSignature: [UInt8]?

    init() {}

    func compare(_ image: CGImage) throws -> Comparison {
        let nextSignature = try Self.signature(for: image)
        let isUnchanged: Bool
        if let lastSentSignature {
            let squaredError = zip(lastSentSignature, nextSignature).reduce(0.0) {
                let difference = Double($1.0) - Double($1.1)
                return $0 + difference * difference
            }
            let meanSquaredError = squaredError
                / (Double(nextSignature.count) * 255 * 255)
            isUnchanged = meanSquaredError <= Self.maximumUnchangedMeanSquaredError
        } else {
            isUnchanged = false
        }
        return Comparison(signature: nextSignature, isUnchanged: isUnchanged)
    }

    mutating func recordBaseline(_ comparison: Comparison) {
        lastSentSignature = comparison.signature
    }

    mutating func reset() {
        lastSentSignature = nil
    }

    private static func signature(for image: CGImage) throws -> [UInt8] {
        let bytesPerPixel = 4
        let bytesPerRow = Self.sampleSize * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: Self.sampleSize * bytesPerRow)
        let didRender = pixels.withUnsafeMutableBytes { buffer -> Bool in
            let bitmapInfo =
                CGBitmapInfo.byteOrder32Big.rawValue
                | CGImageAlphaInfo.noneSkipLast.rawValue
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: Self.sampleSize,
                height: Self.sampleSize,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: bitmapInfo
            ) else {
                return false
            }
            context.interpolationQuality = .low
            context.draw(
                image,
                in: CGRect(
                    x: 0,
                    y: 0,
                    width: CGFloat(Self.sampleSize),
                    height: CGFloat(Self.sampleSize)
                )
            )
            return true
        }
        guard didRender else {
            throw FramePipelineError.renderingFailed
        }

        var signature: [UInt8] = []
        signature.reserveCapacity(Self.sampleSize * Self.sampleSize)
        for offset in stride(from: 0, to: pixels.count, by: bytesPerPixel) {
            let red = Int(pixels[offset])
            let green = Int(pixels[offset + 1])
            let blue = Int(pixels[offset + 2])
            signature.append(UInt8((red * 54 + green * 183 + blue * 19) >> 8))
        }
        return signature
    }
}

struct StaticSceneProcessingThrottle {
    private static let processEveryUnchangedFrameCount = 5
    private let context = CoreImageFrameEnhancer.makeContext()
    private var changeDetector = DisplayFrameChangeDetector()
    private var unchangedFrameCount = 0

    mutating func shouldProcess(_ frame: CapturedFrame) throws -> Bool {
        let image = FrameImageGeometry.orientedImage(
            from: frame.pixelBuffer,
            orientation: frame.orientation
        )
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else {
            throw FramePipelineError.renderingFailed
        }
        let normalized = image.transformed(
            by: CGAffineTransform(
                translationX: -extent.minX,
                y: -extent.minY
            )
        )
        let targetSide = CGFloat(DisplayFrameChangeDetector.sampleSize)
        let targetRect = CGRect(x: 0, y: 0, width: targetSide, height: targetSide)
        let scaled = normalized.transformed(
            by: CGAffineTransform(
                scaleX: targetSide / extent.width,
                y: targetSide / extent.height
            )
        )
        guard let thumbnail = context.createCGImage(
            scaled.cropped(to: targetRect),
            from: targetRect
        ) else {
            throw FramePipelineError.renderingFailed
        }
        let comparison = try changeDetector.compare(thumbnail)
        guard comparison.isUnchanged else {
            unchangedFrameCount = 0
            changeDetector.recordBaseline(comparison)
            return true
        }

        unchangedFrameCount += 1
        guard unchangedFrameCount >= Self.processEveryUnchangedFrameCount else {
            return false
        }
        unchangedFrameCount = 0
        changeDetector.recordBaseline(comparison)
        return true
    }

    mutating func reset() {
        changeDetector.reset()
        unchangedFrameCount = 0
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
            enhancementDurationNanoseconds: DispatchTime.now().uptimeNanoseconds - startedAt,
            qualityFallbackActive: false,
            qualityFallbackMessage: nil
        )
    }

    static func makeContext() -> CIContext {
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device)
        }
        return CIContext()
    }
}

final class BalancedFrameEnhancer: FrameEnhancer, @unchecked Sendable {
    private struct ProcessingKey: Equatable {
        let zoom: Double
        let center: FrameLoopCore.NormalizedPoint
        let layout: DisplayLayout
    }

    private static let maximumHistoryCount = 3
    private static let maximumTranslation: CGFloat = 32

    private let base = CoreImageFrameEnhancer()
    private let context = CoreImageFrameEnhancer.makeContext()
    private var history: [CIImage] = []
    private var sharpnessHistory: [Double] = []
    private var previousImage: CGImage?
    private var previousSequence: UInt64?
    private var processingKey: ProcessingKey?

    func enhance(
        _ frame: CapturedFrame,
        settings: FrameProcessingSettings
    ) throws -> EnhancedFrame {
        let startedAt = DispatchTime.now().uptimeNanoseconds
        guard settings.mode == .balanced else {
            reset()
            return try base.enhance(frame, settings: settings)
        }

        let key = ProcessingKey(
            zoom: settings.zoom,
            center: settings.roiCenter,
            layout: settings.layout
        )
        if processingKey != key ||
            (previousSequence.map { frame.sequence <= $0 } ?? false) {
            reset()
        }
        processingKey = key

        var baseSettings = settings
        baseSettings.mode = .live
        let processed = try base.enhance(frame, settings: baseSettings)
        let currentImage = CIImage(cgImage: processed.image)
        let score = try FrameSharpnessEstimator.score(of: currentImage, using: context)
        let minimumAcceptedScore = (sharpnessHistory.max() ?? 0) * 0.55
        let shouldAccumulate = history.isEmpty || score >= minimumAcceptedScore

        guard shouldAccumulate else {
            previousSequence = frame.sequence
            return EnhancedFrame(
                source: processed.source,
                image: processed.image,
                enhancementDurationNanoseconds: DispatchTime.now().uptimeNanoseconds - startedAt,
                qualityFallbackActive: processed.qualityFallbackActive,
                qualityFallbackMessage: processed.qualityFallbackMessage
            )
        }

        let alignedImage = try align(
            processed.image,
            to: previousImage
        )
        let alignedCIImage = CIImage(cgImage: alignedImage)
        history.append(alignedCIImage)
        sharpnessHistory.append(score)
        if history.count > Self.maximumHistoryCount {
            history.removeFirst()
            sharpnessHistory.removeFirst()
        }
        previousImage = alignedImage
        previousSequence = frame.sequence

        let fused = average(history)
            .applyingFilter(
                "CINoiseReduction",
                parameters: [
                    "inputNoiseLevel": 0.02,
                    "inputSharpness": 0.4,
                ]
            )
        let sharpening = settings.sharpening.isFinite
            ? min(max(settings.sharpening, 0), 1)
            : 0.35
        let output = sharpening > 0
            ? fused.applyingFilter(
                "CIUnsharpMask",
                parameters: [
                    "inputRadius": 1.5,
                    "inputIntensity": sharpening,
                ]
            )
            : fused
        let extent = output.extent.integral
        guard let image = context.createCGImage(output, from: extent) else {
            throw FramePipelineError.renderingFailed
        }

        return EnhancedFrame(
            source: frame,
            image: image,
            enhancementDurationNanoseconds: DispatchTime.now().uptimeNanoseconds - startedAt,
            qualityFallbackActive: false,
            qualityFallbackMessage: nil
        )
    }

    private func align(_ image: CGImage, to reference: CGImage?) throws -> CGImage {
        guard let reference,
              reference.width == image.width,
              reference.height == image.height
        else {
            return image
        }

        let request = VNTranslationalImageRegistrationRequest(targetedCGImage: image)
        try VNImageRequestHandler(cgImage: reference).perform([request])
        guard let observation = request.results?.first else {
            return image
        }

        let alignment = observation.alignmentTransform
        let translationX = min(
            max(alignment.tx, -Self.maximumTranslation),
            Self.maximumTranslation
        )
        let translationY = min(
            max(alignment.ty, -Self.maximumTranslation),
            Self.maximumTranslation
        )
        let extent = CGRect(
            x: 0,
            y: 0,
            width: image.width,
            height: image.height
        )
        let aligned = CIImage(cgImage: image)
            .clampedToExtent()
            .transformed(
                by: CGAffineTransform(
                    a: 1,
                    b: 0,
                    c: 0,
                    d: 1,
                    tx: translationX,
                    ty: translationY
                )
            )
            .cropped(to: extent)
        guard let result = context.createCGImage(aligned, from: extent) else {
            throw FramePipelineError.renderingFailed
        }
        return result
    }

    private func average(_ images: [CIImage]) -> CIImage {
        let scale = 1 / CGFloat(images.count)
        let scaledImages = images.map { image in
            image.applyingFilter(
                "CIColorMatrix",
                parameters: [
                    "inputRVector": CIVector(x: scale, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: scale, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: scale, w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                ]
            )
        }
        guard var result = scaledImages.first else { return CIImage(color: .black) }
        for image in scaledImages.dropFirst() {
            result = image.applyingFilter(
                "CIAdditionCompositing",
                parameters: [kCIInputBackgroundImageKey: result]
            )
        }
        return result
    }

    private func reset() {
        history.removeAll(keepingCapacity: true)
        sharpnessHistory.removeAll(keepingCapacity: true)
        previousImage = nil
        previousSequence = nil
    }
}

final class CoreMLSuperResolutionEnhancer: FrameEnhancer, @unchecked Sendable {
    private struct LoadedModel {
        let model: MLModel
        let inputName: String
        let outputName: String
        let inputConstraint: MLImageConstraint
        let outputConstraint: MLImageConstraint
    }

    private static let modelName = "GlassesZoomSR"
    private static let maximumTileCount = 64
    private static let maximumOutputPixels = 20_000_000
    private static let tileOverlap = 16

    private let bundle: Bundle
    private let context = CoreImageFrameEnhancer.makeContext()
    private let fallback = BalancedFrameEnhancer()
    private var loadedModel: LoadedModel?
    private var modelLoadMessage: String?

    init(bundle: Bundle = .main) {
        self.bundle = bundle
    }

    static func isModelBundled(in bundle: Bundle = .main) -> Bool {
        bundle.url(forResource: modelName, withExtension: "mlmodelc") != nil
    }

    func enhance(
        _ frame: CapturedFrame,
        settings: FrameProcessingSettings
    ) throws -> EnhancedFrame {
        guard settings.mode == .quality else {
            if settings.requestedMode == .quality, settings.mode == .balanced {
                return try makeBalancedFallback(
                    frame,
                    settings: settings,
                    message: modelLoadMessage ?? String(localized: "В комплекте нет модели GlassesZoomSR."),
                    startedAt: DispatchTime.now().uptimeNanoseconds
                )
            }
            return try fallback.enhance(frame, settings: settings)
        }

        let startedAt = DispatchTime.now().uptimeNanoseconds
        do {
            let model = try loadModel()
            let image = try process(frame, settings: settings, model: model)
            return EnhancedFrame(
                source: frame,
                image: image,
                enhancementDurationNanoseconds: DispatchTime.now().uptimeNanoseconds - startedAt,
                qualityFallbackActive: false,
                qualityFallbackMessage: nil
            )
        } catch {
            modelLoadMessage = error.localizedDescription
            return try makeBalancedFallback(
                frame,
                settings: settings,
                message: error.localizedDescription,
                startedAt: startedAt
            )
        }
    }

    private func loadModel() throws -> LoadedModel {
        if let loadedModel {
            return loadedModel
        }
        if let modelLoadMessage {
            throw NSError(
                domain: "GlassesZoom.CoreML",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: modelLoadMessage]
            )
        }
        guard let url = bundle.url(forResource: Self.modelName, withExtension: "mlmodelc") else {
            let message = String(localized: "В комплекте нет модели GlassesZoomSR.")
            modelLoadMessage = message
            throw NSError(
                domain: "GlassesZoom.CoreML",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }

        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        let model = try MLModel(contentsOf: url, configuration: configuration)
        let inputs = model.modelDescription.inputDescriptionsByName.filter { $0.value.type == .image }
        let outputs = model.modelDescription.outputDescriptionsByName.filter { $0.value.type == .image }
        guard inputs.count == 1,
              outputs.count == 1,
              let (inputName, inputDescription) = inputs.first,
              let (outputName, outputDescription) = outputs.first,
              let inputConstraint = inputDescription.imageConstraint,
              let outputConstraint = outputDescription.imageConstraint,
              inputConstraint.pixelsWide > Self.tileOverlap,
              inputConstraint.pixelsHigh > Self.tileOverlap,
              outputConstraint.pixelsWide > inputConstraint.pixelsWide,
              outputConstraint.pixelsHigh > inputConstraint.pixelsHigh
        else {
            let message = String(localized: "Модель должна иметь один image input и один увеличенный image output.")
            modelLoadMessage = message
            throw NSError(
                domain: "GlassesZoom.CoreML",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }

        let loaded = LoadedModel(
            model: model,
            inputName: inputName,
            outputName: outputName,
            inputConstraint: inputConstraint,
            outputConstraint: outputConstraint
        )
        loadedModel = loaded
        return loaded
    }

    private func process(
        _ frame: CapturedFrame,
        settings: FrameProcessingSettings,
        model: LoadedModel
    ) throws -> CGImage {
        var image = FrameImageGeometry.orientedImage(
            from: frame.pixelBuffer,
            orientation: frame.orientation
        )
        if settings.layout != .fullFrame {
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
            image = image.cropped(to: cropRect).transformed(
                by: CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY)
            )
        }

        let sourceExtent = image.extent.integral
        let sourceWidth = Int(sourceExtent.width)
        let sourceHeight = Int(sourceExtent.height)
        let inputWidth = model.inputConstraint.pixelsWide
        let inputHeight = model.inputConstraint.pixelsHigh
        let outputWidth = model.outputConstraint.pixelsWide
        let outputHeight = model.outputConstraint.pixelsHigh
        let scaleX = Double(outputWidth) / Double(inputWidth)
        let scaleY = Double(outputHeight) / Double(inputHeight)
        let targetWidth = Int((Double(sourceWidth) * scaleX).rounded(.up))
        let targetHeight = Int((Double(sourceHeight) * scaleY).rounded(.up))
        let (outputPixelCount, overflow) = targetWidth.multipliedReportingOverflow(by: targetHeight)
        guard sourceWidth > 0,
              sourceHeight > 0,
              !overflow,
              outputPixelCount <= Self.maximumOutputPixels
        else {
            throw FramePipelineError.renderingFailed
        }

        let overlap = Self.tileOverlap
        guard let xTiles = DisplayGeometry.tileSlices(
            length: sourceWidth,
            tileLength: inputWidth,
            overlap: overlap,
            maximumCount: Self.maximumTileCount
        ),
              let yTiles = DisplayGeometry.tileSlices(
                  length: sourceHeight,
                  tileLength: inputHeight,
                  overlap: overlap,
                  maximumCount: Self.maximumTileCount
              )
        else {
            throw NSError(
                domain: "GlassesZoom.CoreML",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "ROI превышает лимит тайлов Core ML.")]
            )
        }
        let (tileCount, tileCountOverflow) = xTiles.count.multipliedReportingOverflow(by: yTiles.count)
        guard !tileCountOverflow, tileCount <= Self.maximumTileCount else {
            throw NSError(
                domain: "GlassesZoom.CoreML",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "ROI превышает лимит тайлов Core ML.")]
            )
        }

        guard let bitmap = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw FramePipelineError.renderingFailed
        }
        bitmap.interpolationQuality = .high

        for yTile in yTiles {
            for xTile in xTiles {
                let inputBuffer = try makeInputBuffer(
                    from: image,
                    x: xTile.origin,
                    y: yTile.origin,
                    model: model
                )
                let provider = try MLDictionaryFeatureProvider(
                    dictionary: [model.inputName: MLFeatureValue(pixelBuffer: inputBuffer)]
                )
                let prediction = try model.model.prediction(from: provider)
                guard let outputBuffer = prediction.featureValue(for: model.outputName)?.imageBufferValue else {
                    throw FramePipelineError.renderingFailed
                }

                let outputImage = CIImage(cvPixelBuffer: outputBuffer)
                let outputRect = CGRect(
                    x: 0,
                    y: 0,
                    width: CGFloat(outputWidth),
                    height: CGFloat(outputHeight)
                )
                guard let tile = context.createCGImage(outputImage, from: outputRect) else {
                    throw FramePipelineError.renderingFailed
                }

                let left = Int((Double(xTile.discardLeading) * scaleX).rounded(.up))
                let bottom = Int((Double(yTile.discardLeading) * scaleY).rounded(.up))
                let validOutputWidth = Int((Double(xTile.validLength) * scaleX).rounded(.up))
                let validOutputHeight = Int((Double(yTile.validLength) * scaleY).rounded(.up))
                let right = xTile.discardTrailing == 0
                    ? outputWidth - validOutputWidth
                    : Int((Double(xTile.discardTrailing) * scaleX).rounded(.up))
                let top = yTile.discardTrailing == 0
                    ? outputHeight - validOutputHeight
                    : Int((Double(yTile.discardTrailing) * scaleY).rounded(.up))
                let cropRect = CGRect(
                    x: CGFloat(left),
                    y: CGFloat(bottom),
                    width: CGFloat(outputWidth - left - right),
                    height: CGFloat(outputHeight - bottom - top)
                )
                guard let croppedTile = tile.cropping(to: cropRect) else {
                    throw FramePipelineError.renderingFailed
                }
                let destination = CGRect(
                    x: CGFloat(Double(xTile.origin) * scaleX + Double(left)),
                    y: CGFloat(Double(yTile.origin) * scaleY + Double(bottom)),
                    width: cropRect.width,
                    height: cropRect.height
                )
                bitmap.draw(croppedTile, in: destination)
            }
        }

        guard let result = bitmap.makeImage() else {
            throw FramePipelineError.renderingFailed
        }
        return result
    }

    private func makeInputBuffer(
        from image: CIImage,
        x: Int,
        y: Int,
        model: LoadedModel
    ) throws -> CVPixelBuffer {
        let width = model.inputConstraint.pixelsWide
        let height = model.inputConstraint.pixelsHigh
        let tileRect = CGRect(
            x: CGFloat(x),
            y: CGFloat(y),
            width: CGFloat(width),
            height: CGFloat(height)
        )
        let tile = image.clampedToExtent()
            .cropped(to: tileRect)
            .transformed(by: CGAffineTransform(translationX: -CGFloat(x), y: -CGFloat(y)))
        var pixelBuffer: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            model.inputConstraint.pixelFormatType,
            attributes as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer else {
            throw FramePipelineError.invalidPixelBuffer
        }
        context.render(
            tile,
            to: pixelBuffer,
            bounds: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)),
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        return pixelBuffer
    }

    private func makeBalancedFallback(
        _ frame: CapturedFrame,
        settings: FrameProcessingSettings,
        message: String,
        startedAt: UInt64
    ) throws -> EnhancedFrame {
        var fallbackSettings = settings
        fallbackSettings.mode = .balanced
        let enhanced = try fallback.enhance(frame, settings: fallbackSettings)
        return EnhancedFrame(
            source: enhanced.source,
            image: enhanced.image,
            enhancementDurationNanoseconds: DispatchTime.now().uptimeNanoseconds - startedAt,
            qualityFallbackActive: true,
            qualityFallbackMessage: message
        )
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
        if settings.readingMode {
            let lines = try ReadingTextRecognizer.recognize(frame.image)
            let cgImage = try ReadingTextRenderer.render(lines)
            return DisplayFrame(
                image: UIImage(cgImage: cgImage, scale: 1, orientation: .up),
                enhancementMode: frame.qualityFallbackActive ? .balanced : settings.mode,
                sequence: source.sequence,
                skipUnchangedFrames: settings.skipUnchangedFrames,
                receivedAtNanoseconds: source.receivedAtNanoseconds,
                decodeDurationNanoseconds: source.decodeDurationNanoseconds,
                enhancementDurationNanoseconds: frame.enhancementDurationNanoseconds,
                adaptationDurationNanoseconds: DispatchTime.now().uptimeNanoseconds - start,
                qualityFallbackActive: frame.qualityFallbackActive,
                qualityFallbackMessage: frame.qualityFallbackMessage
            )
        }
        var image = CIImage(cgImage: frame.image)
        let targetSide = CGFloat(DisplayGeometry.displaySize.width)
        let targetRect = CGRect(x: 0, y: 0, width: targetSide, height: targetSide)

        switch settings.layout {
        case .fullFrame:
            image = Self.aspectFit(image, into: targetRect)
        case .roi, .pictureInPicture:
            image = Self.aspectFill(image, into: targetRect)
        }

        if settings.blackBackgroundEdges {
            image = image.applyingFilter(
                "CIEdges",
                parameters: ["inputIntensity": 2.0]
            )
        } else if settings.monochrome {
            image = image.applyingFilter("CIPhotoEffectMono")
        }

        let brightness = settings.brightness.isFinite
            ? min(max(settings.brightness, -1), 1)
            : 0
        let contrast = settings.contrast.isFinite
            ? min(max(settings.contrast, 0), 4)
            : 1
        let saturation = settings.blackBackgroundEdges || settings.monochrome ? 0.0 : 1.0
        image = image.applyingFilter(
            "CIColorControls",
            parameters: [
                kCIInputBrightnessKey: brightness,
                kCIInputContrastKey: contrast,
                kCIInputSaturationKey: saturation,
            ]
        )
        let edgeBoost = settings.edgeBoost.isFinite
            ? min(max(settings.edgeBoost, 0), 2)
            : 0
        if edgeBoost > 0 {
            image = image.applyingFilter(
                "CIUnsharpMask",
                parameters: [
                    kCIInputRadiusKey: 1.5,
                    kCIInputIntensityKey: edgeBoost,
                ]
            )
        }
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
            enhancementMode: frame.qualityFallbackActive ? .balanced : settings.mode,
            sequence: source.sequence,
            skipUnchangedFrames: settings.skipUnchangedFrames,
            receivedAtNanoseconds: source.receivedAtNanoseconds,
            decodeDurationNanoseconds: source.decodeDurationNanoseconds,
            enhancementDurationNanoseconds: frame.enhancementDurationNanoseconds,
            adaptationDurationNanoseconds: DispatchTime.now().uptimeNanoseconds - start,
            qualityFallbackActive: frame.qualityFallbackActive,
            qualityFallbackMessage: frame.qualityFallbackMessage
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
    private struct BenchmarkKey: Hashable {
        let videoName: String
        let mode: EnhancementMode
        let qualityFallbackActive: Bool

        var modeLabel: String {
            if qualityFallbackActive {
                return "Quality → Balanced fallback"
            }
            switch mode {
            case .live: return "Live"
            case .balanced: return "Balanced"
            case .quality: return "Quality"
            case .automatic: return "Auto"
            }
        }
    }

    private struct BenchmarkTotals {
        var processedFrames = 0
        var decodeMilliseconds = 0.0
        var enhanceMilliseconds = 0.0
        var adaptMilliseconds = 0.0
        var processingFPS = 0.0
        var processingFPSSamples = 0
        var sentFrames = 0
        var sendMilliseconds = 0.0
        var endToEndMilliseconds = 0.0
        var sendFPS = 0.0
        var sendFPSSamples = 0
        var inputFPS = 0.0
        var inputFPSSamples = 0
    }

    private var diagnosticSamples: [DiagnosticMetricsSample] = []
    var diagnosticSampleCount: Int { diagnosticSamples.count }
    private let maximumDiagnosticSamples = 200
    private(set) var status = String(localized: "Остановлено")
    private(set) var isRunning = false
    private(set) var receivedFrameCount: UInt64 = 0
    private(set) var effectiveMode: EnhancementMode = .live
    private(set) var isModeThrottled = false
    private(set) var qualityFallbackActive = false
    private(set) var qualityFallbackMessage: String?
    private(set) var inputFPS: Double?
    private(set) var processingFPS: Double?
    private(set) var completedSendFPS: Double?
    private(set) var decodeMilliseconds: Double?
    private(set) var enhanceMilliseconds: Double?
    private(set) var adaptMilliseconds: Double?
    private(set) var sendMilliseconds: Double?
    private(set) var endToEndMilliseconds: Double?
    private(set) var droppedFrames: UInt64 = 0
    private(set) var unchangedFramesSkipped: UInt64 = 0
    private(set) var thermalState = "—"
    private(set) var batteryPercent: Int?
    private(set) var lastError: String?
    private(set) var latestCapturedFrame: CapturedFrame?

    private var inputRate = FrameRateMeter()
    private var processingRate = FrameRateMeter()
    private var sendRate = FrameRateMeter()
    private var lastInputSequence: UInt64?
    private var reportedSendDrops: UInt64 = 0
    private var benchmarkVideoName: String?
    private var benchmarkTotals: [BenchmarkKey: BenchmarkTotals] = [:]

    var hasBenchmarkMeasurements: Bool { !benchmarkTotals.isEmpty }

    var benchmarkMarkdown: String {
        let ordered = benchmarkTotals.sorted { lhs, rhs in
            if lhs.key.videoName != rhs.key.videoName {
                return lhs.key.videoName.localizedStandardCompare(rhs.key.videoName) == .orderedAscending
            }
            return lhs.key.modeLabel < rhs.key.modeLabel
        }
        guard !ordered.isEmpty else {
            return "# Glasses Zoom simulator benchmark\n\nNo measurements collected yet.\n"
        }

        let rows = ordered.map { key, totals in
            let videoName = key.videoName
                .replacingOccurrences(of: "|", with: "\\|")
                .replacingOccurrences(of: "\n", with: " ")
            let inputFPS = average(totals.inputFPS, count: totals.inputFPSSamples)
            let processingFPS = average(totals.processingFPS, count: totals.processingFPSSamples)
            let sendFPS = average(totals.sendFPS, count: totals.sendFPSSamples)
            let fpsValues = [
                formatAverage(inputFPS ?? 0, count: totals.inputFPSSamples),
                formatAverage(processingFPS ?? 0, count: totals.processingFPSSamples),
                formatAverage(sendFPS ?? 0, count: totals.sendFPSSamples),
            ].joined(separator: " / ")
            let columns = [
                videoName,
                key.modeLabel,
                "\(totals.processedFrames) / \(totals.sentFrames)",
                formatAverage(totals.decodeMilliseconds, count: totals.processedFrames),
                formatAverage(totals.enhanceMilliseconds, count: totals.processedFrames),
                formatAverage(totals.adaptMilliseconds, count: totals.processedFrames),
                formatAverage(totals.sendMilliseconds, count: totals.sentFrames),
                formatAverage(totals.endToEndMilliseconds, count: totals.sentFrames),
                fpsValues,
            ]
            return "| " + columns.joined(separator: " | ") + " |"
        }
        return """
        # Glasses Zoom simulator benchmark

        All timings are arithmetic averages. `send()` is API completion time, not confirmation of physical display refresh. Source video: selected file name only.

        | Video | Mode (effective) | Processed / sent frames | Decode avg (ms) | Enhance avg (ms) | Adapt avg (ms) | send() avg (ms) | Frame→send avg (ms) | Input / processing / completed-send FPS |
        |---|---|---:|---:|---:|---:|---:|---:|---:|
        \(rows.joined(separator: "\n"))
        """
    }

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
        qualityFallbackActive = false
        qualityFallbackMessage = nil
        droppedFrames = 0
        unchangedFramesSkipped = 0
        receivedFrameCount = 0
        latestCapturedFrame = nil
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
        latestCapturedFrame = frame
        inputFPS = inputRate.record(
            frameCount: frameCount,
            at: frame.receivedAtNanoseconds
        )
        if let inputFPS, let benchmarkVideoName {
            let key = BenchmarkKey(
                videoName: benchmarkVideoName,
                mode: effectiveMode,
                qualityFallbackActive: false
            )
            var totals = benchmarkTotals[key, default: BenchmarkTotals()]
            totals.inputFPS += inputFPS
            totals.inputFPSSamples += 1
            benchmarkTotals[key] = totals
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
        qualityFallbackActive = frame.qualityFallbackActive
        qualityFallbackMessage = frame.qualityFallbackMessage
        if frame.qualityFallbackActive {
            effectiveMode = .balanced
        }
        if let benchmarkVideoName {
            let key = BenchmarkKey(
                videoName: benchmarkVideoName,
                mode: frame.enhancementMode,
                qualityFallbackActive: frame.qualityFallbackActive
            )
            var totals = benchmarkTotals[key, default: BenchmarkTotals()]
            totals.processedFrames += 1
            totals.decodeMilliseconds += Double(frame.decodeDurationNanoseconds) / 1_000_000
            totals.enhanceMilliseconds += Double(frame.enhancementDurationNanoseconds) / 1_000_000
            totals.adaptMilliseconds += Double(frame.adaptationDurationNanoseconds) / 1_000_000
            if let processingFPS {
                totals.processingFPS += processingFPS
                totals.processingFPSSamples += 1
            }
            benchmarkTotals[key] = totals
        }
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
        if let benchmarkVideoName {
            let key = BenchmarkKey(
                videoName: benchmarkVideoName,
                mode: frame.enhancementMode,
                qualityFallbackActive: frame.qualityFallbackActive
            )
            var totals = benchmarkTotals[key, default: BenchmarkTotals()]
            totals.sentFrames += 1
            totals.sendMilliseconds += Double(duration) / 1_000_000
            if let endToEndMilliseconds {
                totals.endToEndMilliseconds += endToEndMilliseconds
            }
            if let completedSendFPS {
                totals.sendFPS += completedSendFPS
                totals.sendFPSSamples += 1
            }
            benchmarkTotals[key] = totals
        }
        status = String(localized: "send() завершён; физический показ кадра не подтверждён")
    }

    func beginBenchmarkRun(videoName: String?) {
        benchmarkVideoName = videoName
    }

    func clearBenchmark() {
        benchmarkTotals.removeAll()
    }

    private func average(_ total: Double, count: Int) -> Double? {
        guard count > 0 else { return nil }
        return total / Double(count)
    }

    private func finite(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }

    private func formatAverage(_ total: Double, count: Int) -> String {
        guard let value = average(total, count: count), value.isFinite else { return "—" }
        return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value)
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

    func recordUnchangedFrameSkipped() {
        unchangedFramesSkipped &+= 1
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

    func recordDiagnosticSample(at timestamp: Date = Date()) {
        diagnosticSamples.append(
            DiagnosticMetricsSample(
                timestamp: timestamp,
                inputFPS: finite(inputFPS),
                processingFPS: finite(processingFPS),
                completedSendFPS: finite(completedSendFPS),
                decodeMilliseconds: finite(decodeMilliseconds),
                enhanceMilliseconds: finite(enhanceMilliseconds),
                adaptMilliseconds: finite(adaptMilliseconds),
                sendMilliseconds: finite(sendMilliseconds),
                endToEndMilliseconds: finite(endToEndMilliseconds),
                receivedFrames: receivedFrameCount,
                droppedFrames: droppedFrames,
                unchangedFramesSkipped: unchangedFramesSkipped,
                effectiveMode: String(describing: effectiveMode),
                thermalState: thermalState,
                batteryPercent: batteryPercent
            )
        )
        if diagnosticSamples.count > maximumDiagnosticSamples {
            diagnosticSamples.removeFirst(
                diagnosticSamples.count - maximumDiagnosticSamples
            )
        }
    }

    func makeDiagnosticExport(
        datSDKVersion: String,
        registrationCallbackReceived: Bool,
        connectionState: String,
        cameraPermission: String,
        exportedAt: Date = Date()
    ) throws -> String {
        let report = DiagnosticMetricsReport(
            exportedAt: exportedAt,
            datSDKVersion: datSDKVersion,
            registrationCallbackReceived: registrationCallbackReceived,
            connectionState: connectionState,
            cameraPermission: cameraPermission,
            samples: diagnosticSamples
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(report)
        return String(decoding: data, as: UTF8.self)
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

private struct DiagnosticMetricsReport: Encodable {
    let schemaVersion = 1
    let exportedAt: Date
    let datSDKVersion: String
    let registrationCallbackReceived: Bool
    let connectionState: String
    let cameraPermission: String
    let samples: [DiagnosticMetricsSample]
}

private struct DiagnosticMetricsSample: Encodable {
    let timestamp: Date
    let inputFPS: Double?
    let processingFPS: Double?
    let completedSendFPS: Double?
    let decodeMilliseconds: Double?
    let enhanceMilliseconds: Double?
    let adaptMilliseconds: Double?
    let sendMilliseconds: Double?
    let endToEndMilliseconds: Double?
    let receivedFrames: UInt64
    let droppedFrames: UInt64
    let unchangedFramesSkipped: UInt64
    let effectiveMode: String
    let thermalState: String
    let batteryPercent: Int?
}

actor DisplayFrameSender {
    private let sink: any GlassesDisplaySink
    private let metrics: FrameMetricsModel
    private let gate = LatestSendGate<DisplayFrame>()
    private var pacer: SendPacer
    private var isRunning = false
    private var drainTask: Task<Void, Never>?
    private var reportedDropCount: UInt64 = 0
    private var changeDetector = DisplayFrameChangeDetector()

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
        changeDetector.reset()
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
            var changeComparison: DisplayFrameChangeDetector.Comparison?
            if frame.skipUnchangedFrames {
                do {
                    guard let image = frame.image.cgImage else {
                        throw FramePipelineError.renderingFailed
                    }
                    let comparison = try changeDetector.compare(image)
                    if comparison.isUnchanged {
                        await metrics.recordUnchangedFrameSkipped()
                        nextFrame = await gate.completeCurrentSend()
                        continue
                    }
                    changeComparison = comparison
                } catch {
                    await metrics.recordProcessingFailure(error.localizedDescription)
                    nextFrame = await gate.completeCurrentSend()
                    continue
                }
            }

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
                if let changeComparison {
                    changeDetector.recordBaseline(changeComparison)
                }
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
    private var isFreezingFrame = false
    private var recentFrames: [CapturedFrame] = []
    private var staticSceneThrottle = StaticSceneProcessingThrottle()

    private static let maximumRecentFrameCount = 3

    init(
        sink: any GlassesDisplaySink,
        metrics: FrameMetricsModel,
        settings: FrameProcessingSettings = FrameProcessingSettings(),
        enhancer: any FrameEnhancer = CoreMLSuperResolutionEnhancer(),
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
        isFreezingFrame = false
        recentFrames.removeAll(keepingCapacity: true)
        staticSceneThrottle.reset()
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
        staticSceneThrottle.reset()
        await sender.updateMinimumInterval(settings.minimumSendIntervalNanoseconds)
    }

    func freezeBestFrame() async {
        guard isRunning, !isFreezingFrame, !recentFrames.isEmpty else { return }
        isFreezingFrame = true
        await metrics.setStatus(String(localized: "Selecting sharpest frame…"))
        await source?.stop()
        if let sourceTask {
            await sourceTask.value
        }
        guard isRunning else {
            isFreezingFrame = false
            return
        }

        do {
            let frame = try bestRecentFrame()
            var qualitySettings = settings
            qualitySettings.requestedMode = .quality
            qualitySettings.mode = .quality
            qualitySettings.skipUnchangedFrames = false
            let enhanced = try enhancer.enhance(frame, settings: qualitySettings)
            let output = try adapter.adapt(enhanced, settings: qualitySettings)
            await metrics.recordProcessing(
                output,
                at: DispatchTime.now().uptimeNanoseconds
            )
            await sender.submit(output)
            await sender.finishInput()
            guard isRunning else {
                isFreezingFrame = false
                return
            }
            await metrics.setStatus(
                String(localized: "Best frame sent; camera stopped."),
                isRunning: false
            )
        } catch {
            await metrics.recordProcessingFailure(error.localizedDescription)
            await sender.finishInput()
        }

        isRunning = false
        sourceTask = nil
        source = nil
        recentFrames.removeAll(keepingCapacity: true)
        isFreezingFrame = false
    }

    func stop() async {
        guard isRunning else { return }
        isRunning = false
        isFreezingFrame = false
        recentFrames.removeAll(keepingCapacity: true)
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
        guard isRunning, !isFreezingFrame else { return }
        switch event {
        case .failure(let message):
            await metrics.recordSourceFailure(message)
        case .frame(let frame):
            recentFrames.append(frame)
            if recentFrames.count > Self.maximumRecentFrameCount {
                recentFrames.removeFirst()
            }
            await metrics.recordInput(frame)
            do {
                if settings.skipUnchangedFrames {
                    guard try staticSceneThrottle.shouldProcess(frame) else {
                        await metrics.recordUnchangedFrameSkipped()
                        return
                    }
                }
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
        guard isRunning, !isFreezingFrame else { return }
        await sender.finishInput()
        guard isRunning else { return }
        isRunning = false
        sourceTask = nil
        source = nil
        recentFrames.removeAll(keepingCapacity: true)
        await metrics.setStatus(String(localized: "Видео завершено"), isRunning: false)
    }

    private func bestRecentFrame() throws -> CapturedFrame {
        guard var best = recentFrames.first else {
            throw FramePipelineError.invalidPixelBuffer
        }
        var bestScore = try FrameSharpnessEstimator.score(of: best)
        for frame in recentFrames.dropFirst() {
            let score = try FrameSharpnessEstimator.score(of: frame)
            if score >= bestScore {
                best = frame
                bestScore = score
            }
        }
        return best
    }
}
