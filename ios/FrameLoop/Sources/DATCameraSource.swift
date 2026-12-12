import CoreMedia
import CoreVideo
import Foundation
import MWDATCamera
import MWDATCore

@MainActor
final class DATCameraSource: GlassesSource {
    private let camera: MWDATCamera.Camera
    private let tokenBag = ListenerTokenBag()
    private let sequence = FrameSequenceCounter()
    private var continuation: AsyncStream<SourceEvent>.Continuation?

    init(camera: MWDATCamera.Camera) {
        self.camera = camera
    }

    func start() async throws -> AsyncStream<SourceEvent> {
        guard continuation == nil else {
            throw FramePipelineError.sourceAlreadyRunning
        }

        let (stream, continuation) = AsyncStream<SourceEvent>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        self.continuation = continuation
        let sequence = self.sequence
        let frameToken = camera.stream.videoFramePublisher.listen { frame in
            let startedAt = DispatchTime.now().uptimeNanoseconds
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(frame.sampleBuffer) else {
                continuation.yield(
                    .failure(String(localized: "DAT VideoFrame не содержит CVPixelBuffer."))
                )
                return
            }
            let receivedAt = DispatchTime.now().uptimeNanoseconds
            continuation.yield(
                .frame(
                    CapturedFrame(
                        pixelBuffer: pixelBuffer,
                        sequence: sequence.next(),
                        receivedAtNanoseconds: receivedAt,
                        decodeDurationNanoseconds: receivedAt - startedAt,
                        orientation: .up
                    )
                )
            )
        }
        frameToken.store(in: tokenBag)
        camera.stream.start()
        return stream
    }

    func stop() async {
        camera.stream.stop()
        continuation?.finish()
        continuation = nil
        tokenBag.clear()
    }
}

private final class FrameSequenceCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0

    func next() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        value &+= 1
        return value
    }
}
