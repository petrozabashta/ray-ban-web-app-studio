public actor LatestFrameMailbox<Frame: Sendable> {
    private var latestFrame: Frame?
    private var droppedFrames: UInt64 = 0

    public init() {}

    @discardableResult
    public func submit(_ frame: Frame) -> Bool {
        let didDropFrame = latestFrame != nil
        if didDropFrame {
            droppedFrames &+= 1
        }
        latestFrame = frame
        return didDropFrame
    }

    public func takeLatest() -> Frame? {
        defer { latestFrame = nil }
        return latestFrame
    }

    public func clear() {
        latestFrame = nil
    }

    public func snapshot() -> FrameMailboxSnapshot {
        FrameMailboxSnapshot(
            hasPendingFrame: latestFrame != nil,
            droppedFrames: droppedFrames
        )
    }
}

public struct FrameMailboxSnapshot: Sendable, Equatable {
    public let hasPendingFrame: Bool
    public let droppedFrames: UInt64

    public init(hasPendingFrame: Bool, droppedFrames: UInt64) {
        self.hasPendingFrame = hasPendingFrame
        self.droppedFrames = droppedFrames
    }
}
