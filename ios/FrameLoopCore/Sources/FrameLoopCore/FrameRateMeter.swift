public struct FrameRateMeter: Sendable {
    private let smoothingFactor: Double
    private var lastTimestampNanoseconds: UInt64?
    private var smoothedFPS: Double?

    public init(smoothingFactor: Double = 0.25) {
        self.smoothingFactor = smoothingFactor.isFinite
            ? min(max(smoothingFactor, 0), 1)
            : 0.25
    }

    @discardableResult
    public mutating func record(frameCount: UInt64 = 1, at timestampNanoseconds: UInt64) -> Double? {
        guard frameCount > 0 else { return smoothedFPS }
        guard let lastTimestampNanoseconds else {
            self.lastTimestampNanoseconds = timestampNanoseconds
            return nil
        }

        guard timestampNanoseconds > lastTimestampNanoseconds else {
            self.lastTimestampNanoseconds = timestampNanoseconds
            return smoothedFPS
        }

        let elapsed = Double(timestampNanoseconds - lastTimestampNanoseconds)
        let sampleFPS = Double(frameCount) * 1_000_000_000 / elapsed
        self.lastTimestampNanoseconds = timestampNanoseconds

        if let smoothedFPS {
            self.smoothedFPS =
                smoothedFPS * (1 - smoothingFactor)
                + sampleFPS * smoothingFactor
        } else {
            smoothedFPS = sampleFPS
        }
        return smoothedFPS
    }
}
