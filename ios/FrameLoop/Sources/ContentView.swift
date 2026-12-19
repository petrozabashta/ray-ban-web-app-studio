import SwiftUI
import UniformTypeIdentifiers
import FrameLoopCore
import AVFoundation

struct ContentView: View {
    @Bindable var viewModel: FrameLoopViewModel
    @AppStorage("hasCompletedSetupGuide") private var hasCompletedSetupGuide = false
    @State private var pinchStartZoom = 1.0
    @State private var isPinching = false
    @State private var isSetupGuidePresented = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Text(viewModel.status)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.updatesFrequently)

                    datControls
                    NavigationLink("Device status") {
                        diagnosticsScreen
                    }
                    .buttonStyle(.bordered)
                    NavigationLink("About Glasses Zoom") {
                        aboutScreen
                    }
                    .buttonStyle(.bordered)
                    Button("Show setup guide") {
                        isSetupGuidePresented = true
                    }
                    .buttonStyle(.bordered)
                    videoSimulator
                }
                .padding()
            }
            .navigationTitle("Glasses Zoom")
            .fileImporter(
                isPresented: $viewModel.isVideoImporterPresented,
                allowedContentTypes: [.movie],
                allowsMultipleSelection: false
            ) { result in
                viewModel.handleVideoImportResult(result)
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in
                viewModel.videoAudioPlayback.refreshRouteStatus()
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
            .onAppear {
                if !hasCompletedSetupGuide {
                    isSetupGuidePresented = true
                }
            }
            .sheet(isPresented: $isSetupGuidePresented) {
                SetupGuideView {
                    hasCompletedSetupGuide = true
                    isSetupGuidePresented = false
                }
                .interactiveDismissDisabled()
                .presentationDetents([.large])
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

            HStack {
                Text("Получено кадров")
                Text(String(viewModel.frameMetrics.receivedFrameCount))
                    .monospacedDigit()
            }
            #if DEBUG
            HStack {
                Text("Последняя подпись проверки")
                Text(viewModel.lastSentLabel ?? "—")
            }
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
            VStack(alignment: .leading, spacing: 8) {
                Text("Передать видеофайл на очки")
                    .font(.headline)
                Text("The iPhone decodes supported files and sends video as image frames. Audio uses Bluetooth A2DP separately; playback rate and sync are not guaranteed.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    GlassesAudioRoutePicker()
                        .frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Audio output")
                            .font(.caption.weight(.semibold))
                        Text(viewModel.videoAudioPlayback.status)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                }
                Button("Выбрать видео для очков") {
                    viewModel.presentVideoImporter(forGlasses: true)
                }
                .buttonStyle(.bordered)
                .disabled(
                    viewModel.hasActiveSession
                        || viewModel.frameMetrics.isRunning
                        || viewModel.isPreparingVideoPlayback
                )

                if let name = viewModel.selectedGlassesVideoName {
                    HStack {
                        Text("Файл")
                        Text(name)
                            .lineLimit(1)
                    }
                    .font(.caption)
                }

                if viewModel.isSendingVideoToGlasses {
                    Text(viewModel.frameMetrics.status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if viewModel.videoAudioPlayback.canResumePlayback,
                       !viewModel.videoAudioPlayback.isPlaying {
                        Button("Resume sound") {
                            viewModel.resumeVideoAudio()
                        }
                        .buttonStyle(.bordered)
                    }
                } else if viewModel.isWaitingForVideoAudioRoute {
                    HStack {
                        Button("Отправить видео на очки") {
                            viewModel.startSelectedVideoToGlasses()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(
                            !viewModel.videoAudioPlayback.hasBluetoothA2DPOutput
                                || viewModel.isPreparingVideoPlayback
                        )

                        Button("Cancel audio setup", role: .cancel) {
                            viewModel.cancelVideoAudioSetup()
                        }
                        .buttonStyle(.bordered)
                    }
                } else if viewModel.hasSelectedGlassesVideo {
                    Button("Отправить видео на очки") {
                        viewModel.startSelectedVideoToGlasses()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        viewModel.hasActiveSession
                            || viewModel.isStarting
                            || viewModel.isPreparingVideoPlayback
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(viewModel.glassesInputStatus)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Glasses controls: Up/Down zoom, Left/Right mode, Select freezes.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker(
                "Camera resolution",
                selection: Binding(
                    get: { viewModel.datStreamResolution },
                    set: { viewModel.setDATStreamResolution($0) }
                )
            ) {
                ForEach(DATStreamResolution.allCases) { resolution in
                    Text(resolution.title).tag(resolution)
                }
            }
            .pickerStyle(.menu)
            .disabled(viewModel.hasActiveSession)
            Picker(
                "Requested camera FPS",
                selection: Binding(
                    get: { viewModel.datStreamFrameRate },
                    set: { viewModel.setDATStreamFrameRate($0) }
                )
            ) {
                ForEach(DATStreamFrameRate.allCases) { rate in
                    Text(rate.title).tag(rate)
                }
            }
            .pickerStyle(.menu)
            .disabled(viewModel.hasActiveSession)
            Text("Requested settings may be adapted by DAT to available Bluetooth Classic bandwidth.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if viewModel.hasActiveSession {
                Button(
                    viewModel.isSendingVideoToGlasses
                        ? "Остановить передачу видео"
                        : "Остановить DAT-тест",
                    role: .destructive
                ) {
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
                HStack {
                    Text("Файл")
                    Text(name)
                        .lineLimit(1)
                }
                .font(.caption)
            }

            HStack {
                Button("Выбрать видео") {
                    viewModel.presentVideoImporter(forGlasses: false)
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
                Text("Увеличение")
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

            settingsControls
            displayPreview
            Toggle("Показывать метрики", isOn: $viewModel.showsMetrics)
                .font(.footnote)
            if viewModel.showsMetrics {
                metricsOverlay
            }
            benchmarkControls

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

    private var diagnosticsScreen: some View {
        Form {
            Section("Status") {
                LabeledContent("DAT SDK", value: viewModel.datSDKVersion)
                LabeledContent("Registration", value: viewModel.registrationStatus)
                LabeledContent(
                    "Connection",
                    value: viewModel.diagnosticConnectionStatus
                )
                LabeledContent("Transport", value: viewModel.diagnosticTransportStatus)
                LabeledContent("Camera stream", value: viewModel.cameraStreamStatus)
                LabeledContent(
                    "Incoming resolution",
                    value: viewModel.diagnosticIncomingResolution
                )
                LabeledContent(
                    "Measured input FPS",
                    value: viewModel.diagnosticIncomingFPS
                )
                LabeledContent(
                    "Camera permission",
                    value: viewModel.cameraPermissionStatus
                )
                if let error = viewModel.diagnosticStreamError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
                if let error = viewModel.frameMetrics.lastError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
                if let error = viewModel.diagnosticPermissionError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
                LabeledContent(
                    "Thermal state",
                    value: viewModel.frameMetrics.thermalState
                )
                LabeledContent(
                    "Battery",
                    value: viewModel.frameMetrics.batteryPercent.map { "\($0)%" }
                        ?? String(localized: "Unknown")
                )
                Button("Refresh status") {
                    Task { await viewModel.refreshDiagnostics() }
                }
            }

            Section("Metric export") {
                Text(
                    "Export contains status and numeric metrics only. It excludes images, video, filenames, and personal identifiers."
                )
                .font(.footnote)
                LabeledContent(
                    "Samples in memory",
                    value: String(viewModel.frameMetrics.diagnosticSampleCount)
                )
                Button("Prepare metrics export") {
                    viewModel.prepareDiagnosticExport()
                }
                if let export = viewModel.diagnosticExportText {
                    ShareLink(item: export) {
                        Label("Share metrics JSON", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .navigationTitle("Device status")
        .task {
            await viewModel.refreshDiagnostics()
        }
    }

    private var aboutScreen: some View {
        let info = Bundle.main.infoDictionary ?? [:]
        return Form {
            Section("App information") {
                LabeledContent(
                    "Version",
                    value: info["CFBundleShortVersionString"] as? String ?? "—"
                )
                LabeledContent(
                    "Build",
                    value: info["CFBundleVersion"] as? String ?? "—"
                )
                LabeledContent(
                    "Bundle ID",
                    value: Bundle.main.bundleIdentifier ?? "—"
                )
            }
        }
        .navigationTitle("About Glasses Zoom")
    }

    private var benchmarkControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Select the same video and run once in each mode. Results stay in memory until export or clear.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                ShareLink(item: viewModel.frameMetrics.benchmarkMarkdown) {
                    Label("Export benchmark", systemImage: "square.and.arrow.up")
                }
                .disabled(!viewModel.frameMetrics.hasBenchmarkMeasurements)

                Button("Clear benchmark", role: .destructive) {
                    viewModel.frameMetrics.clearBenchmark()
                }
                .disabled(!viewModel.frameMetrics.hasBenchmarkMeasurements)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var settingsControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button("Auto ROI") {
                viewModel.autoSelectROI()
            }
            .buttonStyle(.bordered)
            .disabled(
                viewModel.isDetectingAutoROI
                    || viewModel.frameMetrics.latestCapturedFrame == nil
            )
            Button("Freeze best frame") {
                viewModel.freezeBestFrame()
            }
            .buttonStyle(.bordered)
            .disabled(
                !viewModel.frameMetrics.isRunning
                    || viewModel.isFreezingBestFrame
                    || viewModel.frameMetrics.latestCapturedFrame == nil
            )
            Toggle(
                "Reading mode",
                isOn: Binding(
                    get: { viewModel.readingMode },
                    set: { viewModel.setReadingMode($0) }
                )
            )

            Picker(
                "Режим обработки",
                selection: Binding(
                    get: { viewModel.enhancementMode },
                    set: { viewModel.setEnhancementMode($0) }
                )
            ) {
                Text("Live").tag(EnhancementMode.live)
                Text("Balanced").tag(EnhancementMode.balanced)
                Text("Quality").tag(EnhancementMode.quality)
                Text("Auto").tag(EnhancementMode.automatic)
            }
            .accessibilityLabel("Режим улучшения изображения")

            Picker(
                "Вывод на дисплей",
                selection: Binding(
                    get: { viewModel.displayLayout },
                    set: { viewModel.setDisplayLayout($0) }
                )
            ) {
                Text("Полный кадр").tag(DisplayLayout.fullFrame)
                Text("ROI").tag(DisplayLayout.roi)
                Text("PiP").tag(DisplayLayout.pictureInPicture)
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Режим вывода на дисплей")

            if viewModel.frameMetrics.isModeThrottled {
                Text("Ограничение по thermal, батарее или FPS: временно применяется Live.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let battery = viewModel.frameMetrics.batteryPercent, battery <= 20 {
                Text("Low battery: processing is temporarily reduced.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if viewModel.frameMetrics.qualityFallbackActive {
                Text(
                    viewModel.frameMetrics.qualityFallbackMessage
                        ?? "Core ML-модель не подключена; используется режим Balanced."
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Picker(
                "Display profile",
                selection: Binding(
                    get: { viewModel.displayProfile },
                    set: { viewModel.setDisplayProfile($0) }
                )
            ) {
                Text("Indoor").tag(DisplayProfile.indoor)
                Text("Outdoor").tag(DisplayProfile.outdoor)
                Text("High contrast").tag(DisplayProfile.highContrast)
                Text("Custom").tag(DisplayProfile.custom)
            }
            .pickerStyle(.menu)

            Toggle(
                "Light contours on black",
                isOn: Binding(
                    get: { viewModel.blackBackgroundEdges },
                    set: { viewModel.setBlackBackgroundEdges($0) }
                )
            )
            Toggle(
                "Monochrome",
                isOn: Binding(
                    get: { viewModel.monochrome },
                    set: { viewModel.setMonochrome($0) }
                )
            )
            Toggle(
                "Skip unchanged frames",
                isOn: Binding(
                    get: { viewModel.skipUnchangedFrames },
                    set: { viewModel.setSkipUnchangedFrames($0) }
                )
            )

            valueSlider(
                "Яркость",
                value: viewModel.brightness,
                range: -1...1,
                accessibilityLabel: "Яркость изображения",
                setValue: viewModel.setBrightness
            )
            valueSlider(
                "Контраст",
                value: viewModel.contrast,
                range: 0...4,
                accessibilityLabel: "Контраст изображения",
                setValue: viewModel.setContrast
            )
            valueSlider(
                "Edge boost",
                value: viewModel.edgeBoost,
                range: 0...2,
                accessibilityLabel: "Edge boost",
                setValue: viewModel.setEdgeBoost
            )
            valueSlider(
                "Интервал send()",
                value: viewModel.sendIntervalMilliseconds,
                range: 100...1_000,
                step: 100,
                accessibilityLabel: "Минимальный интервал отправки",
                suffix: " \(String(localized: "мс"))",
                setValue: viewModel.setSendInterval
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
            ].joined(separator: " / ") + " \(String(localized: "мс"))")
            metric("send() / кадр→завершение", values: [
                format(metrics.sendMilliseconds),
                format(metrics.endToEndMilliseconds),
            ].joined(separator: " / ") + " \(String(localized: "мс"))")
            metric(
                "Сброшено / без изменений / thermal / батарея",
                values: "\(metrics.droppedFrames) / \(metrics.unchangedFramesSkipped) / \(metrics.thermalState) / \(metrics.batteryPercent.map(String.init) ?? "—")%"
            )
            Text(metrics.status)
                .font(.caption2)
                .foregroundStyle(.secondary)
            metric(
                "Режим",
                values: "\(modeTitle(metrics.effectiveMode))\(metrics.isModeThrottled ? " · авто" : "")"
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.black.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private func metric(_ title: LocalizedStringKey, values: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
            Spacer(minLength: 8)
            Text(values)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
        .font(.caption2)
    }

    private func valueSlider(
        _ title: String,
        value: Double,
        range: ClosedRange<Double>,
        step: Double? = nil,
        accessibilityLabel: String,
        suffix: String = "",
        setValue: @escaping @MainActor (Double) -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .frame(minWidth: 92, alignment: .leading)
            Slider(
                value: Binding(
                    get: { value },
                    set: { newValue in
                        Task { @MainActor in setValue(newValue) }
                    }
                ),
                in: range,
                step: step ?? 0.01
            )
            .accessibilityLabel(accessibilityLabel)
            Text("\(value.formatted(.number.precision(.fractionLength(1))))\(suffix)")
                .monospacedDigit()
                .frame(minWidth: 46, alignment: .trailing)
        }
        .font(.caption)
    }

    private func format(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.1f", value)
    }

    private func modeTitle(_ mode: EnhancementMode) -> String {
        return switch mode {
        case .live: String(localized: "Live")
        case .balanced: String(localized: "Balanced")
        case .quality: String(localized: "Quality")
        case .automatic: String(localized: "Auto")
        }
    }
}

private struct SetupGuideStep: Identifiable {
    let id: Int
    let symbol: String
    let title: LocalizedStringKey
    let description: LocalizedStringKey
}

private struct SetupGuideView: View {
    let onComplete: () -> Void
    @State private var currentPage = 0

    private let steps = [
        SetupGuideStep(
            id: 0,
            symbol: "link",
            title: "Connect in Meta AI",
            description: "Tap Connect app in Meta AI on the main screen and finish registration. The app confirms only when the Meta AI callback returns."
        ),
        SetupGuideStep(
            id: 1,
            symbol: "eyeglasses",
            title: "Enable Developer Mode",
            description: "Enable Developer Mode in Meta AI and install DAT on supported glasses using Meta's current instructions."
        ),
        SetupGuideStep(
            id: 2,
            symbol: "viewfinder",
            title: "Start a session",
            description: "Tap Start on the main screen. Camera permission is requested through Meta AI only after that action. Keep the app in the foreground; frames are processed locally. With free Apple ID signing, the provisioning profile expires after 7 days. Re-sign and install over the existing app with the same Apple ID and Bundle ID to preserve local data."
        ),
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                TabView(selection: $currentPage) {
                    ForEach(steps) { step in
                        ScrollView {
                            VStack(spacing: 24) {
                                Image(systemName: step.symbol)
                                    .font(.largeTitle)
                                    .foregroundStyle(.primary)
                                    .accessibilityHidden(true)
                                Text(step.title)
                                    .font(.title2.weight(.semibold))
                                    .multilineTextAlignment(.center)
                                    .accessibilityAddTraits(.isHeader)
                                Text(step.description)
                                    .font(.body)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(32)
                        }
                        .tag(step.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                .frame(maxHeight: .infinity)

                HStack {
                    Button("Back") {
                        currentPage -= 1
                    }
                    .disabled(currentPage == 0)

                    Spacer()

                    Button(currentPage == steps.count - 1 ? "Finish" : "Next") {
                        if currentPage == steps.count - 1 {
                            onComplete()
                        } else {
                            currentPage += 1
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.horizontal)
                .padding(.bottom)
            }
            .navigationTitle("Getting started")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Skip") {
                        onComplete()
                    }
                }
            }
        }
    }
}
