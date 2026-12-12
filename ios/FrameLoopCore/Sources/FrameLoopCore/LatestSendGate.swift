public enum SendAdmission<Frame: Sendable>: Sendable {
    case sendNow(Frame)
    case queued
}

public struct SendGateSnapshot: Sendable, Equatable {
    public let isSending: Bool
    public let hasPendingFrame: Bool
    public let droppedFrames: UInt64

    public init(isSending: Bool, hasPendingFrame: Bool, droppedFrames: UInt64) {
        self.isSending = isSending
        self.hasPendingFrame = hasPendingFrame
        self.droppedFrames = droppedFrames
    }
}

public actor LatestSendGate<Frame: Sendable> {
    private var isSending = false
    private var latestPendingFrame: Frame?
    private var droppedFrames: UInt64 = 0

    public init() {}

    public func enqueue(_ frame: Frame) -> SendAdmission<Frame> {
        guard isSending else {
            isSending = true
            return .sendNow(frame)
        }

        if latestPendingFrame != nil {
            droppedFrames &+= 1
        }
        latestPendingFrame = frame
        return .queued
    }

    public func completeCurrentSend() -> Frame? {
        guard let nextFrame = latestPendingFrame else {
            isSending = false
            return nil
        }
        latestPendingFrame = nil
        return nextFrame
    }

    public func discardPendingFrame() {
        guard latestPendingFrame != nil else { return }
        latestPendingFrame = nil
        droppedFrames &+= 1
    }

    public func snapshot() -> SendGateSnapshot {
        SendGateSnapshot(
            isSending: isSending,
            hasPendingFrame: latestPendingFrame != nil,
            droppedFrames: droppedFrames
        )
    }
}
