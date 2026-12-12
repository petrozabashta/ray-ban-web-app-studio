import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import FrameLoopCore
import Foundation

actor VideoFileSource: GlassesSource {
    private let url: URL
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var continuation: AsyncStream<SourceEvent>.Continuation?
    private var readTask: Task<Void, Never>?
    private var hasSecurityScopedAccess = false
    private var frameSequence: UInt64 = 0
    private var frameOrientation: FrameOrientation = .up
    private var firstPresentationTime: CMTime?
    private var playbackStartNanoseconds: UInt64?

    init(url: URL) {
        self.url = url
    }

    func start() async throws -> AsyncStream<SourceEvent> {
        guard reader == nil else {
            throw VideoFileSourceError.alreadyRunning
        }

        hasSecurityScopedAccess = url.startAccessingSecurityScopedResource()
        do {
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard let track = tracks.first else {
                throw VideoFileSourceError.noVideoTrack
            }

            let transform = try await track.load(.preferredTransform)
            frameOrientation = Self.orientation(for: transform)

            let newReader = try AVAssetReader(asset: asset)
            let settings: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String:
                    Int(kCVPixelFormatType_32BGRA),
            ]
            let newOutput = AVAssetReaderTrackOutput(
                track: track,
                outputSettings: settings
            )
            newOutput.alwaysCopiesSampleData = false
            guard newReader.canAdd(newOutput) else {
                throw VideoFileSourceError.cannotReadVideo
            }
            newReader.add(newOutput)
            guard newReader.startReading() else {
                throw newReader.error ?? VideoFileSourceError.cannotStartReading
            }

            let (stream, continuation) = AsyncStream<SourceEvent>.makeStream(
                bufferingPolicy: .bufferingNewest(1)
            )
            reader = newReader
            output = newOutput
            self.continuation = continuation
            frameSequence = 0
            firstPresentationTime = nil
            playbackStartNanoseconds = nil
            readTask = Task { [weak self] in
                await self?.readFrames()
            }
            return stream
        } catch {
            releaseSecurityScopedAccess()
            throw error
        }
    }

    func stop() async {
        readTask?.cancel()
        reader?.cancelReading()
        if let readTask {
            await readTask.value
        }
        continuation?.finish()
        continuation = nil
        readTask = nil
        output = nil
        reader = nil
        releaseSecurityScopedAccess()
    }

    private func readFrames() async {
        guard let reader, let output else { return }

        while !Task.isCancelled {
            let decodeStartedAt = DispatchTime.now().uptimeNanoseconds
            guard let sampleBuffer = output.copyNextSampleBuffer() else {
                if reader.status == .failed {
                    continuation?.yield(
                        .failure(
                            reader.error?.localizedDescription
                                ?? VideoFileSourceError.cannotReadVideo.localizedDescription
                        )
                    )
                }
                break
            }

            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                continuation?.yield(
                    .failure(VideoFileSourceError.invalidVideoFrame.localizedDescription)
                )
                continue
            }

            let decodedAt = DispatchTime.now().uptimeNanoseconds
            do {
                try await waitForPresentationTime(
                    CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                )
            } catch {
                if !(error is CancellationError) {
                    continuation?.yield(.failure(error.localizedDescription))
                }
                break
            }

            let receivedAt = DispatchTime.now().uptimeNanoseconds
            frameSequence &+= 1
            continuation?.yield(
                .frame(
                    CapturedFrame(
                        pixelBuffer: pixelBuffer,
                        sequence: frameSequence,
                        receivedAtNanoseconds: receivedAt,
                        decodeDurationNanoseconds: decodedAt - decodeStartedAt,
                        orientation: frameOrientation
                    )
                )
            )
        }

        continuation?.finish()
        readTask = nil
        self.output = nil
        self.reader = nil
        releaseSecurityScopedAccess()
    }

    private func waitForPresentationTime(_ presentationTime: CMTime) async throws {
        guard presentationTime.isValid, presentationTime.isNumeric else { return }
        if firstPresentationTime == nil {
            firstPresentationTime = presentationTime
            playbackStartNanoseconds = DispatchTime.now().uptimeNanoseconds
            return
        }
        guard let firstPresentationTime, let playbackStartNanoseconds else { return }

        let elapsedSeconds = CMTimeGetSeconds(
            CMTimeSubtract(presentationTime, firstPresentationTime)
        )
        guard elapsedSeconds.isFinite, elapsedSeconds > 0 else { return }
        let nanoseconds = elapsedSeconds * 1_000_000_000
        guard nanoseconds.isFinite, nanoseconds < Double(UInt64.max) else { return }
        let elapsedNanoseconds = UInt64(nanoseconds)
        let target = playbackStartNanoseconds.addingReportingOverflow(elapsedNanoseconds)
        let now = DispatchTime.now().uptimeNanoseconds
        guard !target.overflow, target.partialValue > now else { return }
        try await Task.sleep(nanoseconds: target.partialValue - now)
    }

    private func releaseSecurityScopedAccess() {
        guard hasSecurityScopedAccess else { return }
        url.stopAccessingSecurityScopedResource()
        hasSecurityScopedAccess = false
    }

    private static func orientation(for transform: CGAffineTransform) -> FrameOrientation {
        guard transform.a.isFinite,
              transform.b.isFinite,
              transform.c.isFinite,
              transform.d.isFinite
        else {
            return .up
        }
        let angle = atan2(transform.b, transform.a) * 180 / .pi
        guard angle.isFinite else { return .up }
        let degrees = (Int(angle.rounded()) % 360 + 360) % 360
        return switch degrees {
        case 45..<135: .right
        case 135..<225: .down
        case 225..<315: .left
        default: .up
        }
    }
}

private enum VideoFileSourceError: LocalizedError {
    case alreadyRunning
    case noVideoTrack
    case cannotReadVideo
    case cannotStartReading
    case invalidVideoFrame

    var errorDescription: String? {
        switch self {
        case .alreadyRunning:
            return String(localized: "Источник видео уже запущен.")
        case .noVideoTrack:
            return String(localized: "В выбранном файле не найдена видеодорожка.")
        case .cannotReadVideo:
            return String(localized: "Не удалось прочитать видеофайл.")
        case .cannotStartReading:
            return String(localized: "Не удалось начать декодирование видео.")
        case .invalidVideoFrame:
            return String(localized: "Видео содержит кадр без изображения.")
        }
    }
}
