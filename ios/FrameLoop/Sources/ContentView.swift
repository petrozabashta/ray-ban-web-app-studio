import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var viewModel: FrameLoopViewModel
    @State private var pinchStartZoom = 1.0
    @State private var isPinching = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Text(viewModel.status)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .accessibilityLiveRegion(.polite)

                    datControls
                    videoSimulator
                }
                .padding()
            }
            .navigationTitle("Frame Loop")
            .fileImporter(
                isPresented: $viewModel.isVideoImporterPresented,
                allowedContentTypes: [.movie],
                allowsMultipleSelection: false
            ) { result in
                viewModel.handleVideoImportResult(result)
            }
            .alert("Ошибка приложения", isPresented: $viewModel.isShowingError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.errorMessage)
            }
            .task {
                while !Task.isCancelled {
                    viewModel.refreshDeviceState()
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                }
            }
        }
    }

    private var datControls: some View {
        VStack(spacing: 12) {
            Text("Подключение очков DAT")
                .font(.title3.weight(.semibold))

            if let image = viewModel.currentImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel("Последнее обработанное изображение")
            } else {
                ContentUnavailableView(
                    "Нет видеокадра",
                    systemImage: "eyeglasses",
                    description: Text("Кадр появится после запуска DAT-сессии.")
                )
                .frame(maxHeight: 220)
            }

            Text("Получено кадров: \(viewModel.frameMetrics.receivedFrameCount)")
            #if DEBUG
            Text("Последняя подпись проверки: \(viewModel.lastSentLabel ?? "—")")
            #endif
            if let error = viewModel.frameMetrics.lastError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            Button("Подключить приложение в Meta AI") {
                Task { await viewModel.registerWithMetaAI() }
            }
            .buttonStyle(.bordered)

            if viewModel.hasActiveSession {
                Button("Остановить DAT-тест", role: .destructive) {
                    viewModel.stopDemo()
                }
                .buttonStyle(.bordered)
            } else {
                Button("Начать DAT-тест camera → display") {
                    viewModel.startDemo()
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isStarting)
            }
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }

    private var videoSimulator: some View {
        VStack(spacing: 12) {
            Text("Симулятор конвейера")
                .font(.title3.weight(.semibold))
            Text("DEMO / MOCK: локальный видеофайл, без очков и облака.")
                .font(.footnote)
                .multilineTextAlignment(.center)

            if let name = viewModel.selectedVideoName {
                Text("Файл: \(name)")
                    .font(.caption)
                    .lineLimit(1)
            }

            HStack {
                Button("Выбрать видео") {
                    viewModel.isVideoImporterPresented = true
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.frameMetrics.isRunning)

                if viewModel.frameMetrics.isRunning {
                    Button("Остановить симулятор", role: .destructive) {
                        viewModel.stopVideoSimulator()
                    }
                    .buttonStyle(.bordered)
                }
            }

            HStack(spacing: 10) {
                Text("Zoom")
                    .accessibilityHidden(true)
                Slider(
                    value: Binding(
                        get: { viewModel.zoom },
                        set: { viewModel.setZoom($0) }
                    ),
                    in: 1...10
                )
                .accessibilityLabel("Цифровое увеличение")
                .accessibilityValue("\(viewModel.zoom.formatted(.number.precision(.fractionLength(1))))×")
                Text("\(viewModel.zoom.formatted(.number.precision(.fractionLength(1))))×")
                    .monospacedDigit()
                    .frame(minWidth: 42, alignment: .trailing)
            }

            displayPreview
            metricsOverlay

            if let error = viewModel.frameMetrics.lastError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }

    private var displayPreview: some View {
        VStack(spacing: 6) {
            Text("Эмуляция дисплея · 600×600")
                .font(.caption.weight(.semibold))
            ZStack {
                Color.black
                if let image = viewModel.simulatorDisplayState.image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                } else {
                    Text("Ожидание кадра")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 320)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(.white.opacity(0.25), lineWidth: 1)
            }
            .accessibilityLabel("Предпросмотр квадратного дисплея 600 на 600")
            .gesture(
                MagnificationGesture()
                    .onChanged { scale in
                        if !isPinching {
                            pinchStartZoom = viewModel.zoom
                            isPinching = true
                        }
                        viewModel.setZoom(pinchStartZoom * Double(scale))
                    }
                    .onEnded { _ in
                        isPinching = false
                        pinchStartZoom = viewModel.zoom
                    }
            )
        }
    }

    private var metricsOverlay: some View {
        let metrics = viewModel.frameMetrics
        return VStack(alignment: .leading, spacing: 5) {
            Text("Метрики frame pipeline")
                .font(.caption.weight(.semibold))
            metric("Вход / обработка / send()", values: [
                format(metrics.inputFPS),
                format(metrics.processingFPS),
                format(metrics.completedSendFPS),
            ].joined(separator: " / ") + " FPS")
            metric("decode / enhance / resize", values: [
                format(metrics.decodeMilliseconds),
                format(metrics.enhanceMilliseconds),
                format(metrics.adaptMilliseconds),
            ].joined(separator: " / ") + " мс")
            metric("send() / кадр→завершение", values: [
                format(metrics.sendMilliseconds),
                format(metrics.endToEndMilliseconds),
            ].joined(separator: " / ") + " мс")
            metric(
                "Сброшено / thermal / батарея",
                values: "\(metrics.droppedFrames) / \(metrics.thermalState) / \(metrics.batteryPercent.map(String.init) ?? "—")%"
            )
            Text(metrics.status)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.black.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private func metric(_ title: String, values: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
            Spacer(minLength: 8)
            Text(values)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
        .font(.caption2)
    }

    private func format(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.1f", value)
    }
}
