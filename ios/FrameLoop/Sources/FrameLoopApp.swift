import SwiftUI

@main
struct FrameLoopApp: App {
    @State private var viewModel = FrameLoopViewModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(viewModel: viewModel)
                .onOpenURL { url in
                    Task {
                        await viewModel.handleCallback(url)
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background {
                        viewModel.stopForBackground()
                    } else if phase == .active {
                        viewModel.resumeFromForeground()
                    }
                }
        }
    }
}
