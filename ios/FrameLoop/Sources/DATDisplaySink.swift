import MWDATDisplay

@MainActor
final class DATDisplaySink: GlassesDisplaySink {
    private let display: MWDATDisplay.Display
    private let onSendCompleted: @MainActor @Sendable (DisplayFrame, String?) -> Void
    private var isRunning = false
    private var nextDebugLabel = 1

    init(
        display: MWDATDisplay.Display,
        onSendCompleted: @escaping @MainActor @Sendable (DisplayFrame, String?) -> Void
    ) {
        self.display = display
        self.onSendCompleted = onSendCompleted
    }

    func start() async throws {
        isRunning = true
    }

    func send(_ frame: DisplayFrame) async throws {
        guard isRunning else {
            throw FramePipelineError.sinkNotRunning
        }

        #if DEBUG
        let label = "test\(nextDebugLabel)"
        let view = MWDATDisplay.FlexBox(direction: .column, spacing: 8) {
            MWDATDisplay.Image(image: frame.image, sizePreset: .fill, cornerRadius: .none)
            MWDATDisplay.Text(label, style: .heading)
        }
        try await display.send(view)
        nextDebugLabel += 1
        onSendCompleted(frame, label)
        #else
        let view = MWDATDisplay.FlexBox(direction: .column, spacing: 8) {
            MWDATDisplay.Image(image: frame.image, sizePreset: .fill, cornerRadius: .none)
        }
        try await display.send(view)
        onSendCompleted(frame, nil)
        #endif
    }

    func stop() async {
        isRunning = false
    }
}
