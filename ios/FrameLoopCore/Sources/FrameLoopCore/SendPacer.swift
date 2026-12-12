public struct SendPacer: Sendable {
    public private(set) var minimumIntervalNanoseconds: UInt64
    private let smoothingFactor: Double
    private let safetyMultiplier: Double
    private var smoothedSendDuration: Double?
    private var nextSendAllowedAt: UInt64 = 0

    public init(
        minimumIntervalNanoseconds: UInt64 = 100_000_000,
        smoothingFactor: Double = 0.25,
        safetyMultiplier: Double = 1.15
    ) {
        self.minimumIntervalNanoseconds = minimumIntervalNanoseconds
        self.smoothingFactor = smoothingFactor.isFinite
            ? min(max(smoothingFactor, 0), 1)
            : 0.25
        self.safetyMultiplier = safetyMultiplier.isFinite
            ? max(safetyMultiplier, 1)
            : 1.15
    }

    public func delayNanoseconds(at now: UInt64) -> UInt64 {
        nextSendAllowedAt > now ? nextSendAllowedAt - now : 0
    }

    public mutating func updateMinimumIntervalNanoseconds(_ interval: UInt64) {
        minimumIntervalNanoseconds = interval
    }

    public mutating func recordSendCompleted(
        durationNanoseconds: UInt64,
        completionTimeNanoseconds: UInt64
    ) {
        let duration = Double(durationNanoseconds)
        if let smoothedSendDuration {
            self.smoothedSendDuration =
                smoothedSendDuration * (1 - smoothingFactor)
                + duration * smoothingFactor
        } else {
            smoothedSendDuration = duration
        }

        let adaptiveInterval = max(
            Double(minimumIntervalNanoseconds),
            (smoothedSendDuration ?? duration) * safetyMultiplier
        )
        let interval = adaptiveInterval >= Double(UInt64.max)
            ? UInt64.max
            : UInt64(adaptiveInterval.rounded(.up))
        let (nextAllowedAt, overflow) = completionTimeNanoseconds.addingReportingOverflow(interval)
        nextSendAllowedAt = overflow ? UInt64.max : nextAllowedAt
    }
}
