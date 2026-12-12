import SwiftUI

struct ContentView: View {
    @Bindable var viewModel: FrameLoopViewModel

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Text(viewModel.status)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .accessibilityLiveRegion(.polite)

                if let image = viewModel.currentImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 300)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .accessibilityLabel("Последний кадр с камеры очков")
                } else {
                    ContentUnavailableView(
                        "Нет видеокадра",
                        systemImage: "eyeglasses",
                        description: Text("Кадр появится после запуска сессии.")
                    )
                    .frame(maxHeight: 300)
                }

                Text("Получено кадров: \(viewModel.receivedFrameCount)")
                    .accessibilityLabel("Получено кадров: \(viewModel.receivedFrameCount)")
                Text("Последняя подпись: \(viewModel.lastSentLabel ?? "—")")

                Button("Подключить приложение в Meta AI") {
                    Task { await viewModel.registerWithMetaAI() }
                }
                .buttonStyle(.bordered)

                if viewModel.hasActiveSession {
                    Button("Остановить тест", role: .destructive) {
                        viewModel.stopDemo()
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button("Начать тест camera → display") {
                        viewModel.startDemo()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.isStarting)
                }
            }
            .padding()
            .navigationTitle("Frame Loop")
            .alert("Ошибка DAT", isPresented: $viewModel.isShowingError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.errorMessage)
            }
        }
    }
}
