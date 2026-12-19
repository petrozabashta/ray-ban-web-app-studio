import CoreVideo
import MWDATCamera
import MWDATCore
import MWDATDisplay
import MWDATInputs
import Observation
import FrameLoopCore
import UIKit

enum DATStreamResolution: String, CaseIterable, Hashable, Identifiable {
    case high
    case medium
    case low

    var id: String { rawValue }

    var sdkValue: StreamingResolution {
        switch self {
        case .high: .high
        case .medium: .medium
        case .low: .low
        }
    }

    var title: String {
        switch self {
        case .high: String(localized: "High (720 × 1280)")
        case .medium: String(localized: "Medium (504 × 896)")
        case .low: String(localized: "Low (360 × 640)")
        }
    }
}

enum DATStreamFrameRate: Int, CaseIterable, Hashable, Identifiable {
    case fps2 = 2
    case fps7 = 7
    case fps15 = 15
    case fps24 = 24
    case fps30 = 30

    var id: Int { rawValue }
    var title: String { "\(rawValue) FPS" }
}

enum GlassesInputAction: Equatable {
    case zoomIn
    case zoomOut
    case previousMode
    case nextMode
    case freeze

    static func action(for event: InputEvent) -> GlassesInputAction? {
        switch event {
        case .nav(let direction, _, _):
            switch direction {
            case .up:
                return .zoomIn
            case .down:
                return .zoomOut
            case .left:
                return .previousMode
            case .right:
                return .nextMode
            }
        case .select:
            return .freeze
        default:
            return nil
        }
    }
}

@Observable
@MainActor
final class FrameLoopViewModel {
    private(set) var status = String(localized: "Подключите приложение к Meta AI")
    private(set) var registrationStatus = String(
        localized: "Registration not confirmed in this app session"
    )
    private(set) var cameraPermissionStatus = String(localized: "Not checked")
    private(set) var diagnosticPermissionError: String?
    private(set) var diagnosticStreamError: String?
    private(set) var cameraStreamStatus = String(localized: "Stream stopped")
    private(set) var diagnosticExportText: String?
    private(set) var currentImage: UIImage?
    private(set) var lastSentLabel: String?
    private(set) var isStarting = false
    var isShowingError = false
    private(set) var errorMessage = ""
    let frameMetrics = FrameMetricsModel()
    let simulatorDisplayState = SimulatorDisplayState()
    let videoAudioPlayback = VideoAudioPlaybackController()
    var isVideoImporterPresented = false
    var showsMetrics = true
    private var isImportingVideoForGlasses = false
    private(set) var isPreparingVideoPlayback = false
    private(set) var isWaitingForVideoAudioRoute = false
    private(set) var isDetectingAutoROI = false
    private(set) var isFreezingBestFrame = false
    private(set) var glassesInputStatus = String(localized: "Phone controls active; glasses controls unavailable.")

    private let wearables: (any WearablesInterface)?
    private var deviceSession: DeviceSession?
    private var inputsCapability: Inputs?
    private var inputsStateToken: (any AnyListenerToken)?
    private var inputsErrorToken: (any AnyListenerToken)?
    private var inputsEventTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var reconnectAttempts = 0
    private var shouldReconnectDAT = false
    private var isInBackground = false
    private var registrationCallbackReceived = false
    private var datSessionGeneration: UUID?
    private var camera: MWDATCamera.Camera?
    private var display: MWDATDisplay.Display?
    private var datFrameSource: (any GlassesSource)?
    private var datDisplaySink: DATDisplaySink?
    private var datPipeline: FramePipeline?
    private var sessionToken: (any AnyListenerToken)?
    private var streamStateToken: (any AnyListenerToken)?
    private var streamErrorToken: (any AnyListenerToken)?
    private var displayStateToken: (any AnyListenerToken)?
    private var displayIsReady = false
    private var capabilitiesAreStarting = false
    private var isPipelineStarting = false
    private var hasObservedStreamingState = false
    private var hasEstablishedDATStream = false
    private var isStopping = false
    private var simulatorPipeline: FramePipeline?
    private var simulatorSettings = FrameProcessingSettings(layout: .roi)
    private var datSettings = FrameProcessingSettings(layout: .roi)
    private(set) var selectedVideoName: String?
    private(set) var selectedGlassesVideoName: String?
    private var selectedGlassesVideoURL: URL?
    private var activeDATVideoURL: URL?
    private(set) var zoom = 1.0
    private(set) var enhancementMode: EnhancementMode = .live
    private(set) var displayLayout: DisplayLayout = .roi
    private(set) var roiCenter = FrameLoopCore.NormalizedPoint.center
    private(set) var readingMode = false
    private(set) var displayProfile: DisplayProfile = .indoor
    private(set) var brightness = 0.0
    private(set) var contrast = 1.0
    private(set) var edgeBoost = 0.0
    private(set) var blackBackgroundEdges = false
    private(set) var monochrome = false
    private(set) var skipUnchangedFrames = true
    private(set) var sendIntervalMilliseconds = 100.0
    private(set) var datStreamResolution = DATStreamResolution.medium
    private(set) var datStreamFrameRate = DATStreamFrameRate.fps15

    init() {
        do {
            try Wearables.configure()
            wearables = Wearables.shared
        } catch {
            wearables = nil
            status = String(localized: "Не удалось настроить DAT")
            presentError(localizedDATErrorMessage(error))
        }
    }

    func registerWithMetaAI() async {
        guard let wearables else {
            presentError(String(localized: "DAT SDK не настроен."))
            return
        }

        do {
            try await wearables.startRegistration()
            registrationStatus = String(localized: "Waiting for Meta AI callback")
            status = String(localized: "Завершите подключение в Meta AI")
        } catch {
            presentError(localizedDATErrorMessage(error))
        }
    }

    func handleCallback(_ url: URL) async {
        guard let wearables else { return }

        do {
            if try await wearables.handleUrl(url) {
                registrationCallbackReceived = true
                registrationStatus = String(
                    localized: "Meta AI callback received this session"
                )
                status = String(localized: "Возврат из Meta AI обработан")
            }
        } catch {
            presentError(localizedDATErrorMessage(error))
        }
    }

    func startDemo() {
        beginDATSession(videoURL: nil)
    }

    func startSelectedVideoToGlasses() {
        guard !isPreparingVideoPlayback, !hasActiveSession else { return }
        guard let selectedGlassesVideoURL else {
            presentError(String(localized: "Сначала выберите видео для очков."))
            return
        }
        isPreparingVideoPlayback = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await videoAudioPlayback.prepare(url: selectedGlassesVideoURL)
            isPreparingVideoPlayback = false

            guard !isInBackground else {
                videoAudioPlayback.stop()
                return
            }

            switch result {
            case .ready, .noAudioTrack:
                isWaitingForVideoAudioRoute = false
                beginDATSession(videoURL: selectedGlassesVideoURL)
            case .bluetoothRouteRequired:
                isWaitingForVideoAudioRoute = true
            case .failed(let message):
                isWaitingForVideoAudioRoute = false
                presentError(message)
            }
        }
    }

    func cancelVideoAudioSetup() {
        isWaitingForVideoAudioRoute = false
        videoAudioPlayback.stop()
    }

    func resumeVideoAudio() {
        videoAudioPlayback.resumePlayback()
    }

    private func beginDATSession(videoURL: URL?) {
        guard !isStarting, deviceSession == nil else { return }
        guard !frameMetrics.isRunning else {
            presentError(String(localized: "Сначала остановите текущий видеосимулятор."))
            return
        }
        guard wearables != nil else {
            presentError(String(localized: "DAT SDK не настроен."))
            return
        }

        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectAttempts = 0
        shouldReconnectDAT = true
        activeDATVideoURL = videoURL
        startDATSession()
    }

    private func startDATSession() {
        guard shouldReconnectDAT, !isInBackground,
              !isStarting, deviceSession == nil
        else {
            return
        }
        guard !frameMetrics.isRunning else {
            shouldReconnectDAT = false
            presentError(String(localized: "Сначала остановите текущий видеосимулятор."))
            return
        }
        guard let wearables else {
            shouldReconnectDAT = false
            presentError(String(localized: "DAT SDK не настроен."))
            return
        }

        frameMetrics.beginBenchmarkRun(videoName: nil)
        isStarting = true
        isStopping = false
        status = String(localized: "Подключение к очкам…")
        lastSentLabel = nil
        currentImage = nil
        displayIsReady = false
        hasObservedStreamingState = false
        hasEstablishedDATStream = false
        cameraStreamStatus = String(localized: "Stream stopped")
        diagnosticStreamError = nil

        do {
            let selector = AutoDeviceSelector(
                wearables: wearables,
                filter: { $0.supportsDisplay() }
            )
            let session = try wearables.createSession(deviceSelector: selector)
            deviceSession = session
            datSessionGeneration = UUID()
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
                    let message = localizedDATErrorMessage(error)
                    self.diagnosticStreamError = message
                    self.cameraStreamStatus = String(localized: "Stream error")
                    self.presentError(message)
                }
            }.store(in: sessionTokenBag)
            try session.start()
        } catch {
            isStarting = false
            isStopping = false
            deviceSession = nil
            datSessionGeneration = nil
            sessionToken = nil
            sessionTokenBag.clear()
            shouldReconnectDAT = false
            status = String(localized: "Не удалось начать сессию")
            let message = localizedDATErrorMessage(error)
            diagnosticStreamError = message
            cameraStreamStatus = String(localized: "Stream error")
            presentError(message)
        }
    }

    func stopDemo() {
        shouldReconnectDAT = false
        reconnectTask?.cancel()
        reconnectTask = nil
        isWaitingForVideoAudioRoute = false
        videoAudioPlayback.stop()
        guard let deviceSession else {
            status = String(localized: "Сессия остановлена")
            return
        }
        isStopping = true
        status = String(localized: "Остановка сессии…")
        let session = deviceSession
        let pipeline = datPipeline
        Task { @MainActor in
            await pipeline?.stop()
            session.stop()
        }
    }

    func startVideoSimulator(url: URL) {
        guard deviceSession == nil else {
            presentError(String(localized: "Сначала остановите DAT-сессию."))
            return
        }
        guard !frameMetrics.isRunning else {
            presentError(String(localized: "Сначала остановите текущий видеосимулятор."))
            return
        }
        selectedVideoName = url.lastPathComponent
        frameMetrics.beginBenchmarkRun(videoName: url.lastPathComponent)
        updateAdaptiveSettings()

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
        datSettings.zoom = nextZoom
        updateRunningPipelines()
    }

    func setEnhancementMode(_ mode: EnhancementMode) {
        enhancementMode = mode
        updateAdaptiveSettings()
    }

    func setDisplayLayout(_ layout: DisplayLayout) {
        displayLayout = layout
        simulatorSettings.layout = layout
        datSettings.layout = layout
        updateRunningPipelines()
    }

    func setReadingMode(_ enabled: Bool) {
        readingMode = enabled
        simulatorSettings.readingMode = enabled
        datSettings.readingMode = enabled
        updateRunningPipelines()
    }

    func setDisplayProfile(_ profile: DisplayProfile) {
        displayProfile = profile
        switch profile {
        case .indoor:
            brightness = 0
            contrast = 1
        case .outdoor:
            brightness = 0.04
            contrast = 1.25
        case .highContrast:
            brightness = 0
            contrast = 1.7
        case .custom:
            break
        }
        simulatorSettings.displayProfile = profile
        datSettings.displayProfile = profile
        simulatorSettings.brightness = brightness
        datSettings.brightness = brightness
        simulatorSettings.contrast = contrast
        datSettings.contrast = contrast
        updateRunningPipelines()
    }

    func setBlackBackgroundEdges(_ enabled: Bool) {
        blackBackgroundEdges = enabled
        simulatorSettings.blackBackgroundEdges = enabled
        datSettings.blackBackgroundEdges = enabled
        updateRunningPipelines()
    }

    func setMonochrome(_ enabled: Bool) {
        monochrome = enabled
        simulatorSettings.monochrome = enabled
        datSettings.monochrome = enabled
        updateRunningPipelines()
    }

    func setSkipUnchangedFrames(_ enabled: Bool) {
        skipUnchangedFrames = enabled
        simulatorSettings.skipUnchangedFrames = enabled
        datSettings.skipUnchangedFrames = enabled
        updateRunningPipelines()
    }

    func setROICenter(_ point: FrameLoopCore.NormalizedPoint) {
        guard point.x.isFinite, point.y.isFinite else { return }
        let nextPoint = FrameLoopCore.NormalizedPoint(
            x: min(max(point.x, 0), 1),
            y: min(max(point.y, 0), 1)
        )
        roiCenter = nextPoint
        simulatorSettings.roiCenter = nextPoint
        datSettings.roiCenter = nextPoint
        updateRunningPipelines()
    }

    func autoSelectROI() {
        guard !isDetectingAutoROI else { return }
        guard let frame = frameMetrics.latestCapturedFrame else {
            presentError(String(localized: "No recent frame is available for Auto ROI."))
            return
        }

        isDetectingAutoROI = true
        Task { @MainActor in
            defer { isDetectingAutoROI = false }
            do {
                let center = try await Task.detached(priority: .userInitiated) {
                    try AutoROIDetector.center(for: frame)
                }.value
                guard let center else {
                    presentError(String(localized: "No face or readable text was found."))
                    return
                }
                setROICenter(center)
                setDisplayLayout(.roi)
            } catch {
                presentError(error.localizedDescription)
            }
        }
    }

    func freezeBestFrame() {
        guard !isFreezingBestFrame, frameMetrics.isRunning else { return }
        let pipeline = deviceSession == nil ? simulatorPipeline : datPipeline
        guard let pipeline else { return }

        isFreezingBestFrame = true
        Task { @MainActor in
            await pipeline.freezeBestFrame()
            isFreezingBestFrame = false
        }
    }

    func setBrightness(_ value: Double) {
        brightness = value.isFinite ? min(max(value, -1), 1) : 0
        displayProfile = .custom
        simulatorSettings.displayProfile = .custom
        datSettings.displayProfile = .custom
        simulatorSettings.brightness = brightness
        datSettings.brightness = brightness
        updateRunningPipelines()
    }

    func setContrast(_ value: Double) {
        contrast = value.isFinite ? min(max(value, 0), 4) : 1
        displayProfile = .custom
        simulatorSettings.displayProfile = .custom
        datSettings.displayProfile = .custom
        simulatorSettings.contrast = contrast
        datSettings.contrast = contrast
        updateRunningPipelines()
    }

    func setEdgeBoost(_ value: Double) {
        edgeBoost = value.isFinite ? min(max(value, 0), 2) : 0
        simulatorSettings.edgeBoost = edgeBoost
        datSettings.edgeBoost = edgeBoost
        updateRunningPipelines()
    }

    func setSendInterval(milliseconds: Double) {
        let value = milliseconds.isFinite ? min(max(milliseconds, 100), 1_000) : 100
        sendIntervalMilliseconds = value
        let nanoseconds = UInt64(value * 1_000_000)
        simulatorSettings.minimumSendIntervalNanoseconds = nanoseconds
        datSettings.minimumSendIntervalNanoseconds = nanoseconds
        updateRunningPipelines()
    }

    func handleVideoImportResult(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else {
                presentError(String(localized: "Видео не выбрано."))
                return
            }
            if isImportingVideoForGlasses {
                videoAudioPlayback.stop()
                isWaitingForVideoAudioRoute = false
                selectedGlassesVideoURL = url
                selectedGlassesVideoName = url.lastPathComponent
            } else {
                startVideoSimulator(url: url)
            }
        case .failure(let error):
            if let cocoaError = error as? CocoaError,
               cocoaError.code == .userCancelled {
                return
            }
            presentError(error.localizedDescription)
        }
    }

    func presentVideoImporter(forGlasses: Bool) {
        isImportingVideoForGlasses = forGlasses
        isVideoImporterPresented = true
    }

    func stopVideoSimulator() {
        guard let pipeline = simulatorPipeline else { return }
        Task { @MainActor in
            await pipeline.stop()
            frameMetrics.beginBenchmarkRun(videoName: nil)
            if simulatorPipeline === pipeline {
                simulatorPipeline = nil
            }
        }
    }

    func stopForBackground() {
        isInBackground = true
        shouldReconnectDAT = false
        reconnectTask?.cancel()
        reconnectTask = nil
        isWaitingForVideoAudioRoute = false
        videoAudioPlayback.stop()
        if deviceSession != nil {
            stopDemo()
        }
        if frameMetrics.isRunning, deviceSession == nil {
            stopVideoSimulator()
        }
    }

    func resumeFromForeground() {
        guard isInBackground else { return }
        isInBackground = false
        if deviceSession == nil {
            status = String(localized: "App returned to foreground. Tap Start to reconnect.")
        }
    }

    func refreshDeviceState() {
        videoAudioPlayback.refreshRouteStatus()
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
        updateAdaptiveSettings()
        frameMetrics.recordDiagnosticSample()
    }

    func refreshDiagnostics() async {
        guard let wearables else {
            cameraPermissionStatus = String(localized: "Permission status unavailable")
            return
        }

        do {
            let permission = try await wearables.checkPermissionStatus(.camera)
            diagnosticPermissionError = nil
            cameraPermissionStatus = permission == .granted
                ? String(localized: "Camera permission granted")
                : String(localized: "Camera permission not granted")
        } catch {
            cameraPermissionStatus = String(localized: "Permission status unavailable")
            diagnosticPermissionError = localizedDATErrorMessage(error)
        }
    }

    func setDATStreamResolution(_ resolution: DATStreamResolution) {
        guard !hasActiveSession else { return }
        datStreamResolution = resolution
    }

    func setDATStreamFrameRate(_ frameRate: DATStreamFrameRate) {
        guard !hasActiveSession else { return }
        datStreamFrameRate = frameRate
    }

    func prepareDiagnosticExport() {
        do {
            diagnosticExportText = try frameMetrics.makeDiagnosticExport(
                datSDKVersion: datSDKVersion,
                registrationCallbackReceived: registrationCallbackReceived,
                connectionState: diagnosticConnectionStatus,
                cameraPermission: cameraPermissionStatus
            )
        } catch {
            presentError(error.localizedDescription)
        }
    }

    var diagnosticConnectionStatus: String {
        if reconnectTask != nil {
            return String(localized: "Reconnecting")
        }
        guard deviceSession != nil else {
            return String(localized: "Disconnected")
        }
        return isStarting
            ? String(localized: "Connecting")
            : String(localized: "Session active")
    }

    var diagnosticTransportStatus: String {
        String(
            localized: "Camera: Bluetooth Classic configured; display and control: Bluetooth LE. DAT does not expose the active transport."
        )
    }

    var diagnosticIncomingResolution: String {
        guard hasActiveSession else {
            return String(localized: "Not available")
        }
        guard let frame = frameMetrics.latestCapturedFrame else {
            return String(localized: "Not available")
        }
        let width = CVPixelBufferGetWidth(frame.pixelBuffer)
        let height = CVPixelBufferGetHeight(frame.pixelBuffer)
        return "\(width) × \(height)"
    }

    var diagnosticIncomingFPS: String {
        guard hasActiveSession else {
            return String(localized: "Not available")
        }
        guard let inputFPS = frameMetrics.inputFPS else {
            return String(localized: "Not available")
        }
        return "\(inputFPS.formatted(.number.precision(.fractionLength(1)))) FPS"
    }

    var datSDKVersion: String { "1.1.1" }

    var hasActiveSession: Bool { deviceSession != nil || reconnectTask != nil }
    var isSendingVideoToGlasses: Bool {
        activeDATVideoURL != nil && hasActiveSession
    }
    var hasSelectedGlassesVideo: Bool { selectedGlassesVideoURL != nil }

    private var sessionTokenBag = ListenerTokenBag()

    private func updateAdaptiveSettings() {
        let thermalLevel: FrameLoopCore.ThermalLevel
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermalLevel = .nominal
        case .fair: thermalLevel = .fair
        case .serious: thermalLevel = .serious
        case .critical: thermalLevel = .critical
        @unknown default: thermalLevel = .fair
        }
        let battery = UIDevice.current.batteryLevel
        let batteryPercent = battery >= 0 ? Double(battery * 100) : nil
        let effectiveMode = AdaptiveModePolicy.effectiveMode(
            requested: enhancementMode,
            qualityModelAvailable: CoreMLSuperResolutionEnhancer.isModelBundled(in: .main),
            load: DeviceLoad(
                thermalLevel: thermalLevel,
                batteryPercent: batteryPercent,
                processingFPS: frameMetrics.processingFPS
            )
        )
        let isThrottled =
            thermalLevel == .serious
            || thermalLevel == .critical
            || (batteryPercent.map { $0 <= 20 } ?? false)
            || (frameMetrics.processingFPS.map { $0 > 0 && $0 < 12 } ?? false)

        simulatorSettings.requestedMode = enhancementMode
        datSettings.requestedMode = enhancementMode
        simulatorSettings.mode = effectiveMode
        datSettings.mode = effectiveMode
        frameMetrics.updateEffectiveMode(
            effectiveMode,
            throttled: isThrottled,
            qualityFallback: enhancementMode == .quality && effectiveMode == .balanced
        )
        updateRunningPipelines()
    }

    private func updateRunningPipelines() {
        if let simulatorPipeline, frameMetrics.isRunning {
            let settings = simulatorSettings
            Task {
                await simulatorPipeline.updateSettings(settings)
            }
        }
        if let datPipeline, frameMetrics.isRunning {
            let settings = datSettings
            Task {
                await datPipeline.updateSettings(settings)
            }
        }
    }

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
            let shouldReconnect = shouldReconnectDAT
                && !isStopping
                && !isInBackground
                && (hasEstablishedDATStream || reconnectAttempts > 0)
            finishSession()
            if shouldReconnect {
                scheduleReconnect()
            } else {
                shouldReconnectDAT = false
            }
        case .starting, .idle, .paused, .stopping:
            break
        @unknown default:
            status = String(localized: "Неизвестное состояние сессии")
        }
    }

    private func startCapabilities(in session: DeviceSession) async {
        guard let wearables else {
            isStarting = false
            presentError(String(localized: "DAT SDK не настроен."))
            return
        }

        do {
            if activeDATVideoURL == nil {
                var permission = try await wearables.checkPermissionStatus(.camera)
                guard deviceSession === session, !isStopping else { return }
                if permission != .granted {
                    if reconnectAttempts > 0 {
                        shouldReconnectDAT = false
                        isStarting = false
                        let message = String(
                            localized: "Camera access is unavailable during automatic reconnect. Tap Start to try again."
                        )
                        status = message
                        presentError(message)
                        session.stop()
                        return
                    }
                    status = String(localized: "Подтвердите доступ к камере в Meta AI")
                    permission = try await wearables.requestPermission(.camera)
                }
                guard deviceSession === session, !isStopping else { return }
                guard permission == .granted else {
                    shouldReconnectDAT = false
                    isStarting = false
                    status = String(localized: "Доступ к камере очков не предоставлен")
                    presentError(status)
                    session.stop()
                    return
                }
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
            let source: any GlassesSource
            if let activeDATVideoURL {
                source = VideoFileSource(url: activeDATVideoURL)
                cameraStreamStatus = String(localized: "Подготовка локальных видеокадров")
                diagnosticStreamError = nil
            } else {
                startInputs(in: session)
                let configuration = StreamConfiguration(
                    videoCodec: .raw,
                    resolution: datStreamResolution.sdkValue,
                    frameRate: UInt(datStreamFrameRate.rawValue)
                )
                guard let camera = try session.addCamera(config: configuration) else {
                    shouldReconnectDAT = false
                    isStarting = false
                    let message = String(localized: "DAT не создал поток камеры.")
                    diagnosticStreamError = message
                    cameraStreamStatus = String(localized: "Stream error")
                    presentError(message)
                    session.stop()
                    return
                }
                self.camera = camera
                cameraStreamStatus = String(localized: "Waiting for camera stream")
                diagnosticStreamError = nil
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
                        let message = localizedDATErrorMessage(error)
                        self.diagnosticStreamError = message
                        self.cameraStreamStatus = String(localized: "Stream error")
                        self.presentError(message)
                    }
                }
                streamErrorToken = streamError
                streamError.store(in: sessionTokenBag)
                source = DATCameraSource(camera: camera)
            }

            guard let sessionGeneration = datSessionGeneration else { return }
            let sink = DATDisplaySink(display: display) { [weak self] frame, label in
                guard let self,
                      self.datSessionGeneration == sessionGeneration,
                      !self.isStopping
                else {
                    return
                }
                self.currentImage = frame.image
                self.lastSentLabel = label
                if self.activeDATVideoURL == nil {
                    self.status = String(localized: "send() завершён")
                }
            }
            datFrameSource = source
            datDisplaySink = sink
            status = activeDATVideoURL == nil
                ? String(localized: "Ожидание запуска камеры и дисплея…")
                : String(localized: "Ожидание дисплея для видео…")
            startDATPipelineIfReady(in: session)
        } catch {
            guard deviceSession === session, !isStopping else { return }
            shouldReconnectDAT = false
            isStarting = false
            status = String(localized: "Не удалось запустить камеру или дисплей")
            let message = localizedDATErrorMessage(error)
            diagnosticStreamError = message
            cameraStreamStatus = String(localized: "Stream error")
            presentError(message)
            session.stop()
        }
    }

    private func scheduleReconnect() {
        guard let delay = DATReconnectBackoff.delayNanoseconds(
            forAttempt: reconnectAttempts + 1
        ) else {
            shouldReconnectDAT = false
            status = String(
                localized: "Reconnect attempts exhausted. Tap Start to try again."
            )
            return
        }

        reconnectAttempts += 1
        status = String(localized: "Connection lost; retrying…")
        reconnectTask?.cancel()
        reconnectTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  self.shouldReconnectDAT,
                  !self.isInBackground
            else {
                return
            }
            self.reconnectTask = nil
            self.startDATSession()
        }
    }

    private func startInputs(in session: DeviceSession) {
        do {
            let configuration = InputsConfiguration(
                sources: [.neuralBand, .captouch],
                consumeBack: false
            )
            guard let inputs = try session.addInputs(configuration: configuration) else {
                glassesInputStatus = String(
                    localized: "Phone controls active; glasses controls unavailable."
                )
                return
            }

            inputsCapability = inputs
            glassesInputStatus = String(localized: "Connecting glasses controls…")
            let stateToken = inputs.statePublisher.listen { [weak self] state in
                Task { @MainActor [weak self] in
                    self?.handleInputsState(state, session: session)
                }
            }
            inputsStateToken = stateToken
            stateToken.store(in: sessionTokenBag)

            let errorToken = inputs.errorPublisher.listen { [weak self] error in
                Task { @MainActor [weak self] in
                    guard let self, self.deviceSession === session else { return }
                    self.glassesInputStatus = String(
                        localized: "Phone controls active; glasses controls unavailable."
                    )
                    self.presentError(self.message(for: error))
                }
            }
            inputsErrorToken = errorToken
            errorToken.store(in: sessionTokenBag)

            inputsEventTask = Task { @MainActor [weak self] in
                for await event in inputs.events {
                    guard !Task.isCancelled else { break }
                    guard let self, self.deviceSession === session else { continue }
                    self.handleGlassesInput(event)
                }
            }
        } catch {
            glassesInputStatus = String(
                localized: "Phone controls active; glasses controls unavailable."
            )
            presentError(
                String(localized: "Glasses controls could not be started.")
                    + "\n"
                    + localizedDATErrorMessage(error)
            )
        }
    }

    private func handleInputsState(_ state: InputsState, session: DeviceSession) {
        guard deviceSession === session else { return }
        switch state {
        case .active:
            glassesInputStatus = String(localized: "Glasses controls active")
        case .activating:
            glassesInputStatus = String(localized: "Connecting glasses controls…")
        case .inactive, .deactivating:
            glassesInputStatus = String(
                localized: "Phone controls active; glasses controls unavailable."
            )
        @unknown default:
            glassesInputStatus = String(
                localized: "Phone controls active; glasses controls unavailable."
            )
        }
    }

    private func handleGlassesInput(_ event: InputEvent) {
        guard let action = GlassesInputAction.action(for: event) else { return }
        switch action {
        case .zoomIn:
            setZoom(zoom + 0.25)
        case .zoomOut:
            setZoom(zoom - 0.25)
        case .previousMode:
            cycleEnhancementMode(by: -1)
        case .nextMode:
            cycleEnhancementMode(by: 1)
        case .freeze:
            freezeBestFrame()
        }
    }

    private func cycleEnhancementMode(by offset: Int) {
        let modes: [EnhancementMode] = [.live, .balanced, .quality, .automatic]
        guard let index = modes.firstIndex(of: enhancementMode) else { return }
        let nextIndex = (index + offset + modes.count) % modes.count
        setEnhancementMode(modes[nextIndex])
    }

    private func message(for error: InputsError) -> String {
        switch error {
        case .permissionDenied:
            return String(localized: "Glasses input was denied; use phone controls.")
        case .activationTimeout:
            return String(localized: "Glasses input timed out; use phone controls.")
        case .activationFailed:
            return String(localized: "Glasses input is unavailable; use phone controls.")
        case .capabilityUnavailable:
            return String(localized: "Glasses input is unavailable; use phone controls.")
        case .deviceDisconnected, .connectionClosed:
            return String(localized: "Glasses input connection closed; use phone controls.")
        case .communicationError:
            return String(localized: "Glasses input failed; use phone controls.")
        @unknown default:
            return String(localized: "Glasses input failed; use phone controls.")
        }
    }

    private func startDATPipelineIfReady(in session: DeviceSession) {
        guard deviceSession === session,
              displayIsReady,
              !isStopping,
              !isPipelineStarting,
              datPipeline == nil,
              let source = datFrameSource,
              let sink = datDisplaySink
        else {
            return
        }

        updateAdaptiveSettings()
        isPipelineStarting = true
        datSettings.zoom = zoom
        let pipeline = FramePipeline(
            sink: sink,
            metrics: frameMetrics,
            settings: datSettings
        )
        datPipeline = pipeline
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if let videoURL = activeDATVideoURL {
                    switch await videoAudioPlayback.prepare(url: videoURL) {
                    case .ready, .noAudioTrack:
                        break
                    case .bluetoothRouteRequired:
                        shouldReconnectDAT = false
                        isPipelineStarting = false
                        presentError(videoAudioPlayback.status)
                        session.stop()
                        return
                    case .failed(let message):
                        shouldReconnectDAT = false
                        isPipelineStarting = false
                        presentError(message)
                        session.stop()
                        return
                    }
                }

                try await pipeline.start(source: source)
                guard self.deviceSession === session,
                      self.datPipeline === pipeline,
                      !self.isStopping
                else {
                    await pipeline.stop()
                    return
                }
                self.isPipelineStarting = false
                if self.activeDATVideoURL != nil {
                    self.isStarting = false
                    self.hasEstablishedDATStream = true
                    self.reconnectAttempts = 0
                    self.cameraStreamStatus = String(localized: "Передача видеокадров")
                    if let videoURL = self.activeDATVideoURL,
                       self.videoAudioPlayback.hasAudioTrack {
                        self.videoAudioPlayback.startPreparedPlayback(url: videoURL)
                        self.status = String(
                            localized: "Video frames are being sent to the glasses."
                        )
                    } else {
                        self.status = String(
                            localized: "Video frames are being sent without audio."
                        )
                    }
                }
            } catch {
                guard self.deviceSession === session else { return }
                self.isPipelineStarting = false
                self.isStarting = false
                self.videoAudioPlayback.stop()
                self.status = String(localized: "Не удалось начать обработку кадров")
                self.presentError(error.localizedDescription)
                self.stopDATPipeline()
                session.stop()
            }
        }
    }

    private func handleStreamState(_ state: StreamState, session: DeviceSession) {
        guard deviceSession === session, !isStopping else { return }
        switch state {
        case .streaming:
            hasObservedStreamingState = true
            hasEstablishedDATStream = true
            reconnectAttempts = 0
            isStarting = false
            cameraStreamStatus = String(localized: "Streaming")
            status = String(localized: "Получение кадров с очков…")
        case .waitingForDevice:
            cameraStreamStatus = String(localized: "Waiting for device")
        case .starting:
            cameraStreamStatus = String(localized: "Starting")
        case .paused:
            cameraStreamStatus = String(localized: "Paused")
        case .stopping:
            cameraStreamStatus = String(localized: "Stopping")
        case .stopped:
            cameraStreamStatus = String(localized: "Stream stopped")
            if hasObservedStreamingState {
                status = String(localized: "Поток камеры остановлен")
                isStarting = false
                hasObservedStreamingState = false
                presentError(String(localized: "Поток камеры DAT остановлен."))
                stopDATPipeline()
                session.stop()
            }
        @unknown default:
            cameraStreamStatus = String(localized: "Unknown stream state")
        }
    }

    private func handleDisplayState(_ state: DisplayState, session: DeviceSession) {
        guard deviceSession === session, !isStopping else { return }
        switch state {
        case .started:
            displayIsReady = true
            status = String(localized: "Дисплей подключён; запускаю pipeline…")
            startDATPipelineIfReady(in: session)
        case .stopped:
            displayIsReady = false
            status = String(localized: "Дисплей остановлен")
            if !isStopping {
                isStarting = false
                if datPipeline != nil {
                    let message = String(localized: "Дисплей очков остановлен.")
                    diagnosticStreamError = message
                    presentError(message)
                    stopDATPipeline()
                }
                session.stop()
            }
        case .starting, .stopping:
            break
        @unknown default:
            status = String(localized: "Неизвестное состояние дисплея")
        }
    }

    private func stopDATPipeline() {
        let pipeline = datPipeline
        datPipeline = nil
        datFrameSource = nil
        datDisplaySink = nil
        isPipelineStarting = false
        guard let pipeline else { return }
        Task {
            await pipeline.stop()
        }
    }

    private func finishSession() {
        stopDATPipeline()
        videoAudioPlayback.stop()
        isWaitingForVideoAudioRoute = false
        inputsEventTask?.cancel()
        inputsEventTask = nil
        inputsCapability = nil
        inputsStateToken = nil
        inputsErrorToken = nil
        sessionToken = nil
        streamStateToken = nil
        streamErrorToken = nil
        displayStateToken = nil
        sessionTokenBag.clear()
        deviceSession = nil
        datSessionGeneration = nil
        camera = nil
        display = nil
        currentImage = nil
        displayIsReady = false
        cameraStreamStatus = String(localized: "Stream stopped")
        capabilitiesAreStarting = false
        isPipelineStarting = false
        hasObservedStreamingState = false
        isStarting = false
        isStopping = false
        hasEstablishedDATStream = false
        glassesInputStatus = String(
            localized: "Phone controls active; glasses controls unavailable."
        )
        status = String(localized: "Сессия остановлена")
    }

    private func presentError(_ message: String) {
        errorMessage = message
        isShowingError = true
    }
}
