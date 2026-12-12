import XCTest
@testable import FrameLoopCore

final class AdaptiveModePolicyTests: XCTestCase {
    func testAutomaticModeUsesBalancedWithoutDevicePressure() {
        let mode = AdaptiveModePolicy.effectiveMode(
            requested: .automatic,
            load: DeviceLoad(thermalLevel: .nominal, batteryPercent: 80, processingFPS: 30)
        )

        XCTAssertEqual(mode, .balanced)
    }

    func testSeriousThermalStateLowBatteryAndLowFPSDowngradeToLive() {
        let loads = [
            DeviceLoad(thermalLevel: .serious, batteryPercent: 80, processingFPS: 30),
            DeviceLoad(thermalLevel: .nominal, batteryPercent: 15, processingFPS: 30),
            DeviceLoad(thermalLevel: .nominal, batteryPercent: 80, processingFPS: 8),
        ]

        for load in loads {
            XCTAssertEqual(
                AdaptiveModePolicy.effectiveMode(requested: .quality, load: load),
                .live
            )
        }
    }

    func testRequestedModeReturnsWhenDevicePressureClears() {
        let mode = AdaptiveModePolicy.effectiveMode(
            requested: .quality,
            qualityModelAvailable: true,
            load: DeviceLoad(thermalLevel: .nominal, batteryPercent: 60, processingFPS: 24)
        )

        XCTAssertEqual(mode, .quality)
    }

    func testQualityFallsBackToBalancedWhenModelIsUnavailable() {
        let mode = AdaptiveModePolicy.effectiveMode(
            requested: .quality,
            load: DeviceLoad(thermalLevel: .nominal, batteryPercent: 60, processingFPS: 24)
        )

        XCTAssertEqual(mode, .balanced)
    }
}
