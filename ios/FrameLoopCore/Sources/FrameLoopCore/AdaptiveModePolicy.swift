public enum EnhancementMode: Sendable, Equatable, Hashable, CaseIterable {
    case live
    case balanced
    case quality
    case automatic
}

public enum ThermalLevel: Sendable, Equatable {
    case nominal
    case fair
    case serious
    case critical
}

public struct DeviceLoad: Sendable {
    public let thermalLevel: ThermalLevel
    public let batteryPercent: Double?
    public let processingFPS: Double?

    public init(
        thermalLevel: ThermalLevel,
        batteryPercent: Double?,
        processingFPS: Double?
    ) {
        self.thermalLevel = thermalLevel
        self.batteryPercent = batteryPercent
        self.processingFPS = processingFPS
    }
}

public enum AdaptiveModePolicy {
    public static func effectiveMode(
        requested: EnhancementMode,
        qualityModelAvailable: Bool = false,
        load: DeviceLoad
    ) -> EnhancementMode {
        let constrainedThermalState = load.thermalLevel == .serious || load.thermalLevel == .critical
        let lowBattery = load.batteryPercent.map { $0.isFinite && $0 <= 20 } ?? false
        let lowFPS = load.processingFPS.map { $0.isFinite && $0 > 0 && $0 < 12 } ?? false

        guard !constrainedThermalState, !lowBattery, !lowFPS else { return .live }
        if requested == .quality, !qualityModelAvailable { return .balanced }
        return requested == .automatic ? .balanced : requested
    }
}
