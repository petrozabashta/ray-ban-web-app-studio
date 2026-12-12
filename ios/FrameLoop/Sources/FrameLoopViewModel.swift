import MWDATCamera
import MWDATCore
import MWDATDisplay
import Observation
import UIKit

@Observable
@MainActor
final class FrameLoopViewModel {
    private(set) var status = "Подключите приложение к Meta AI"
    private(set) var currentImage: UIImage?
    private(set) var receivedFrameCount = 0
    private(set) var lastSentLabel: String?
    private(set) var isStarting = false
    var isShowingError = false
    private(set) var errorMessage = ""
    let frameMetrics = FrameMetricsModel()
    let simulatorDisplayState = SimulatorDisplayState()
    var isVideoImporterPresented = false

    private let wearables: (any WearablesInterface)?
    private var deviceSession: DeviceSession?
    private var camera: MWDATCamera.Camera?
    private var display: MWDATDisplay.Display?
    private var sessionToken: (any AnyListenerToken)?
    private var streamStateToken: (any AnyListenerToken)?
    private var frameToken: (any AnyListenerToken)?
    private var streamErrorToken: (any AnyListenerToken)?
    private var displayStateToken: (any AnyListenerToken)?
    private var pendingImage: UIImage?
    private var displayIsReady = false
    private var capabilitiesAreStarting = false
    private var isSending = false
    private var isStopping = false
    private var displaySendFailed = false
    private var nextLabelNumber = 1
    private var simulatorPipeline: FramePipeline?
    private var simulatorSettings = FrameProcessingSettings(layout: .roi)
    private(set) var selectedVideoName: String?
    private(set) var zoom = 1.0

    init() {
        do {
            try Wearables.configure()
            wearables = Wearables.shared
        } catch {
            wearables = nil
            status = "Не удалось настроить DAT"
            presentError(error.localizedDescription)
        }
    }

    func registerWithMetaAI() async {
        guard let wearables else {
            presentError("DAT SDK не настроен.")
            return
        }

        do {
            try await wearables.startRegistration()
            status = "Завершите подключение в Meta AI"
        } catch {
            presentError(error.localizedDescription)
        }
    }

    func handleCallback(_ url: URL) async {
        guard let wearables else { return }

        do {
            if try await wearables.handleUrl(url) {
                status = "Возврат из Meta AI обработан"
            }
        } catch {
            presentError(error.localizedDescription)
        }
    }

    func startDemo() {
        guard !isStarting, deviceSession == nil else { return }
        guard let wearables else {
            presentError("DAT SDK не настроен.")
            return
        }

        isStarting = true
        isStopping = false
        status = "Подключение к очкам…"
        receivedFrameCount = 0
        nextLabelNumber = 1
        lastSentLabel = nil
        displaySendFailed = false

        do {
            let selector = AutoDeviceSelector(
                wearables: wearables,
                filter: { $0.supportsDisplay() }
            )
            let session = try wearables.createSession(deviceSelector: selector)
            deviceSession = session
            let stateToken = session.statePublisher.listen { [weak self] state in
                Task { @MainActor [weak self] in
                    self?.handleSessionState(state, session: session)
                }
            }
            sessionToken = stateToken
            stateToken.store(in: sessionTokenBag)
            session.errorPublisher.listen { [weak self] error in
                Task { @MainActor [weak self] in
                    guard let self, self.deviceSession === session else { return }
                    self.presentError(error.localizedDescription)
                }
            }.store(in: sessionTokenBag)
            try session.start()
        } catch {
            isStarting = false
            deviceSession = nil
            sessionToken = nil
            sessionTokenBag.clear()
            status = "Не удалось начать сессию"
            presentError(error.localizedDescription)
        }
    }

    func stopDemo() {
        guard let deviceSession else { return }
        isStopping = true
        status = "Остановка сессии…"
        deviceSession.stop()
    }

    func startVideoSimulator(url: URL) {
        guard !frameMetrics.isRunning else {
            presentError("Сначала остановите текущий видеосимулятор.")
            return
        }
        selectedVideoName = url.lastPathComponent

        let source = VideoFileSource(url: url)
        let sink = SimulatorDisplaySink(state: simulatorDisplayState)
        let pipeline = FramePipeline(
            sink: sink,
            metrics: frameMetrics,
            settings: simulatorSettings
        )
        simulatorPipeline = pipeline

        Task { @MainActor in
            do {
                try await pipeline.start(source: source)
                refreshDeviceState()
            } catch {
                frameMetrics.recordSourceFailure(error.localizedDescription)
                presentError(error.localizedDescription)
            }
        }
    }

    func setZoom(_ value: Double) {
        let nextZoom = value.isFinite ? min(max(value, 1), 10) : 1
        zoom = nextZoom
        simulatorSettings.zoom = nextZoom
        guard let simulatorPipeline, frameMetrics.isRunning else { return }
        let settings = simulatorSettings
        Task {
            await simulatorPipeline.updateSettings(settings)
        }
    }

    func handleVideoImportResult(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else {
                presentError("Видео не выбрано.")
                return
            }
            startVideoSimulator(url: url)
        case .failure(let error):
            if let cocoaError = error as? CocoaError,
               cocoaError.code == .userCancelled {
                return
            }
            presentError(error.localizedDescription)
        }
    }

    func stopVideoSimulator() {
        guard let pipeline = simulatorPipeline else { return }
        Task { @MainActor in
            await pipeline.stop()
            if simulatorPipeline === pipeline {
                simulatorPipeline = nil
            }
        }
    }

    func refreshDeviceState() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let level = UIDevice.current.batteryLevel
        let battery = level >= 0 ? Int((level * 100).rounded()) : nil
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "nominal"
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        @unknown default: thermal = "unknown"
        }
        frameMetrics.updateDeviceState(thermalState: thermal, batteryPercent: battery)
    }

    var hasActiveSession: Bool { deviceSession != nil }

    private var sessionTokenBag = ListenerTokenBag()

    private func handleSessionState(_ state: DeviceSessionState, session: DeviceSession) {
        guard let activeSession = deviceSession, activeSession === session else { return }

        switch state {
        case .started:
            guard !capabilitiesAreStarting else { return }
            capabilitiesAreStarting = true
            Task { @MainActor in
                await startCapabilities(in: session)
            }
        case .stopped:
            finishSession()
        case .starting, .idle, .paused, .stopping:
            break
        @unknown default:
            status = "Неизвестное состояние сессии"
        }
    }

    private func startCapabilities(in session: DeviceSession) async {
        guard let wearables else {
            isStarting = false
            presentError("DAT SDK не настроен.")
            return
        }

        do {
            var permission = try await wearables.checkPermissionStatus(.camera)
            guard deviceSession === session, !isStopping else { return }
            if permission != .granted {
                status = "Подтвердите доступ к камере в Meta AI"
                permission = try await wearables.requestPermission(.camera)
            }
            guard deviceSession === session, !isStopping else { return }
            guard permission == .granted else {
                isStarting = false
                status = "Доступ к камере очков не предоставлен"
                return
            }

            let display = try session.addDisplay()
            self.display = display
            let displayToken = display.statePublisher.listen { [weak self] state in
                Task { @MainActor [weak self] in
                    self?.handleDisplayState(state, session: session)
                }
            }
            displayStateToken = displayToken
            displayToken.store(in: sessionTokenBag)
            display.start()

            let configuration = StreamConfiguration(
                videoCodec: .raw,
                resolution: .high,
                frameRate: 15
            )
            guard let camera = try session.addCamera(config: configuration) else {
                isStarting = false
                presentError("DAT не создал поток камеры.")
                return
            }
            self.camera = camera
            let streamToken = camera.stream.statePublisher.listen { [weak self] state in
                Task { @MainActor [weak self] in
                    self?.handleStreamState(state, session: session)
                }
            }
            streamStateToken = streamToken
            streamToken.store(in: sessionTokenBag)
            let streamError = camera.stream.errorPublisher.listen { [weak self] error in
                Task { @MainActor [weak self] in
                    guard let self, self.deviceSession === session else { return }
                    self.presentError(error.localizedDescription)
                }
            }
            streamErrorToken = streamError
            streamError.store(in: sessionTokenBag)
            let framesToken = camera.stream.videoFramePublisher.listen { [weak self] frame in
                guard let image = frame.makeUIImage() else { return }
                Task { @MainActor [weak self] in
                    self?.receive(image, session: session)
                }
            }
            frameToken = framesToken
            framesToken.store(in: sessionTokenBag)

            status = "Ожидание первого кадра…"
            camera.stream.start()
        } catch {
            guard deviceSession === session, !isStopping else { return }
            isStarting = false
            status = "Не удалось запустить камеру или дисплей"
            presentError(error.localizedDescription)
        }
    }

    private func handleStreamState(_ state: StreamState, session: DeviceSession) {
        guard deviceSession === session, !isStopping else { return }
        if state == .streaming {
            isStarting = false
            status = "Получение кадров с очков…"
        } else if state == .stopped {
            status = "Поток камеры остановлен"
        }
    }

    private func handleDisplayState(_ state: DisplayState, session: DeviceSession) {
        guard deviceSession === session, !isStopping else { return }
        switch state {
        case .started:
            displayIsReady = true
            status = "Дисплей подключён; ожидание кадров…"
            sendPendingFrameIfPossible()
        case .stopped:
            displayIsReady = false
            status = "Дисплей остановлен"
        case .starting, .stopping:
            break
        @unknown default:
            status = "Неизвестное состояние дисплея"
        }
    }

    private func receive(_ image: UIImage, session: DeviceSession) {
        guard deviceSession === session, !isStopping else { return }
        currentImage = image
        receivedFrameCount += 1
        pendingImage = image
        sendPendingFrameIfPossible()
    }

    private func sendPendingFrameIfPossible() {
        guard displayIsReady,
              !displaySendFailed,
              !isStopping,
              !isSending,
              let image = pendingImage,
              let display,
              let session = deviceSession
        else {
            return
        }

        pendingImage = nil
        isSending = true
        let label = "test\(nextLabelNumber)"
        let view = MWDATDisplay.FlexBox(direction: .column, spacing: 8) {
            MWDATDisplay.Image(image: image, sizePreset: .fill, cornerRadius: .none)
            MWDATDisplay.Text(label, style: .heading)
        }

        Task { @MainActor in
            defer {
                if deviceSession === session {
                    isSending = false
                    sendPendingFrameIfPossible()
                }
            }

            do {
                try await display.send(view)
                guard deviceSession === session, !isStopping else { return }
                lastSentLabel = label
                nextLabelNumber += 1
                status = "На дисплее: \(label)"
            } catch {
                guard deviceSession === session, !isStopping else { return }
                pendingImage = nil
                displaySendFailed = true
                status = "Не удалось отправить кадр"
                presentError(error.localizedDescription)
            }
        }
    }

    private func finishSession() {
        sessionToken = nil
        streamStateToken = nil
        frameToken = nil
        streamErrorToken = nil
        displayStateToken = nil
        sessionTokenBag.clear()
        deviceSession = nil
        camera = nil
        display = nil
        currentImage = nil
        pendingImage = nil
        displayIsReady = false
        capabilitiesAreStarting = false
        isStarting = false
        isSending = false
        isStopping = false
        displaySendFailed = false
        status = "Сессия остановлена"
    }

    private func presentError(_ message: String) {
        errorMessage = message
        isShowingError = true
    }
}
