import SwiftUI

@main
struct FrameLoopApp: App {
    @State private var viewModel = FrameLoopViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView(viewModel: viewModel)
                .onOpenURL { url in
                    Task {
                        await viewModel.handleCallback(url)
                    }
                }
        }
    }
}
