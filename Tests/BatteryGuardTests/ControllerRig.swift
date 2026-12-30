import Foundation
import BatteryGuardShared
@testable import batteryguardd

/// Nachbildung der SMC-Schalter; merkt sich den zuletzt geschriebenen Zustand.
final class FakeChargeHardware: ChargeHardware {
    let hasChargeControl: Bool
    let hasDischargeControl: Bool
    var chargingEnabled = true
    var adapterConnected = true
    var writesSucceed = true
    var hasMagSafeLED = false
    var ledWritesSucceed = true
    /// false: AppleSMC nicht erreichbar oder eine Schalterabfrage gescheitert.
    var switchesKnown = true

    init(chargeControl: Bool = true, dischargeControl: Bool = true) {
        hasChargeControl = chargeControl
        hasDischargeControl = dischargeControl
    }

    func keyExists(_ key: String) -> Bool { hasMagSafeLED && key == "ACLC" }
    func verifyChargingEnabled(_ expected: Bool) -> SMCClient.ControlReadback {
        chargingEnabled == expected ? .matches : .drift
    }
    func verifyAdapterConnected(_ expected: Bool) -> SMCClient.ControlReadback {
        adapterConnected == expected ? .matches : .drift
    }
    func setChargingEnabled(_ enabled: Bool) -> Bool {
        if writesSucceed { chargingEnabled = enabled }
        return writesSucceed
    }
    func setAdapterConnected(_ connected: Bool) -> Bool {
        if writesSucceed { adapterConnected = connected }
        return writesSucceed
    }
    func setMagSafeLED(_ color: SMCClient.MagSafeColor) -> Bool { writesSucceed && ledWritesSucceed }
    func restoreNormal() -> Bool {
        if writesSucceed { chargingEnabled = true; adapterConnected = true }
        return writesSucceed
    }
}

/// Die Ladesteuerung ohne echte Hardware: falsche SMC-Schalter, falsches macOS-Limit,
/// Besitzdatei in einem eigenen Temp-Ordner.
final class ControllerRig {
    final class Limit: @unchecked Sendable {
        var current = 100
        var steps = [80, 85, 90, 95, 100]
        /// Jeder Schreibversuch, auch ein abgelehnter.
        var writes: [Int] = []
        var accepts = true
        func set(_ value: Int) -> Bool {
            writes.append(value)
            if accepts { current = value }
            return accepts
        }
    }

    let hardware: FakeChargeHardware
    let limit: Limit
    let controller: BatteryController
    private let directory: URL
    /// Ob macOS das softwareseitige Trennen gerade zulässt (nicht bei externem Monitor).
    var allowsAdapterDisconnect = true
    var externalDisplayConnected = false
    private var desktop: DesktopEnvironment.Snapshot {
        .init(externalDisplayConnected: externalDisplayConnected || !allowsAdapterDisconnect, lidClosed: false,
              allowsAdapterDisconnect: allowsAdapterDisconnect)
    }

    init(chargeControl: Bool = true, dischargeControl: Bool = true) {
        let limit = Limit()
        let hardware = FakeChargeHardware(chargeControl: chargeControl, dischargeControl: dischargeControl)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("bg-rig-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let systemLimit = SystemChargeLimitController(driver: .init(
            availableLimits: { limit.steps },
            currentLimit: { limit.current },
            setLimit: { limit.set($0) },
            setLimitDirect: { limit.set($0) }),
            ownershipPath: directory.appendingPathComponent("original.json").path)
        self.limit = limit
        self.hardware = hardware
        self.directory = directory
        controller = BatteryController(hardware: hardware, systemLimit: systemLimit)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    static func battery(_ percent: Int, plugged: Bool = true, charging: Bool = false,
                        temperature: Double = 25) -> BatteryInfo {
        var battery = BatteryInfo()
        battery.percent = percent
        battery.pluggedIn = plugged
        battery.isCharging = charging
        battery.temperatureCelsius = temperature
        return battery
    }

    @discardableResult
    func step(_ config: BGConfig, _ battery: BatteryInfo) -> ControllerDecision {
        return controller.step(config: config.sanitized(), battery: battery, dryRun: false, desktop: desktop)
    }

    func sleep(_ config: BGConfig, _ battery: BatteryInfo) {
        controller.prepareForSleep(config: config.sanitized(), battery: battery, dryRun: false, desktop: desktop)
    }

    /// Wie `main.swift` nach dem Aufwachen.
    func wake() { controller.invalidateHardwareCache() }
}
