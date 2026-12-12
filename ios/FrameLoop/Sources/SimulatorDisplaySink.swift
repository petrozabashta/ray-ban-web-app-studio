import Observation
import UIKit

@Observable
@MainActor
final class SimulatorDisplayState {
    private(set) var image: UIImage?
    private(set) var sequence: UInt64?

    func display(_ frame: DisplayFrame) {
        image = frame.image
        sequence = frame.sequence
    }
}

@MainActor
final class SimulatorDisplaySink: GlassesDisplaySink {
    private let state: SimulatorDisplayState
    private var isRunning = false

    init(state: SimulatorDisplayState) {
        self.state = state
    }

    func start() async throws {
        isRunning = true
    }

    func send(_ frame: DisplayFrame) async throws {
        guard isRunning else {
            throw FramePipelineError.sinkNotRunning
        }
        state.display(frame)
    }

    func stop() async {
        isRunning = false
    }
}
