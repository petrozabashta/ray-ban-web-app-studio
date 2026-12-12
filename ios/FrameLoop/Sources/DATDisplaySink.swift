import Foundation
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
        do {
            try await display.send(view)
        } catch {
            throw DATDisplaySendError(message: localizedDATErrorMessage(error))
        }
        nextDebugLabel += 1
        onSendCompleted(frame, label)
        #else
        let view = MWDATDisplay.FlexBox(direction: .column, spacing: 8) {
            MWDATDisplay.Image(image: frame.image, sizePreset: .fill, cornerRadius: .none)
        }
        do {
            try await display.send(view)
        } catch {
            throw DATDisplaySendError(message: localizedDATErrorMessage(error))
        }
        onSendCompleted(frame, nil)
        #endif
    }

    func stop() async {
        isRunning = false
    }
}

func localizedDATErrorMessage(_ error: Error) -> String {
    String(format: String(localized: "DAT error: %@"), error.localizedDescription)
}

private struct DATDisplaySendError: LocalizedError {
    let message: String

    var errorDescription: String? {
        message
    }
}
