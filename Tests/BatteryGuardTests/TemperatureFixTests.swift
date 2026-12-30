import Foundation
import Testing
import BatteryGuardShared
@testable import batteryguardd

/// Fehler rund um Hitze- und Kälteschutz.
struct TemperatureFixTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// Mac ohne separate Ladesperre im macOS-Limit-Modus: gehalten wird über den Netzteil-Schalter.
    func limitModeWithHeatProtection() -> BGConfig {
        var config = BGConfig()
        config.mode = .systemLimit
        config.heatProtectionCelsius = 40
        return config
    }

    func coldProtection() -> BGConfig {
        var config = BGConfig()
        config.coldProtectionCelsius = 5
        return config
    }

    func plan(_ kind: BGSpecialPlanKind, target: Int) -> BGConfig {
        var config = coldProtection()
        config.specialChargePlan = BGSpecialChargePlan(kind: kind, targetPercent: target,
            createdAt: now, expiresAt: now.addingTimeInterval(3600))
        return config
    }

    func evaluate(_ config: BGConfig, percent: Int, temperature: Double,
                  previous: ControllerDecision? = nil) -> ControllerDecision {
        ControllerLogic.evaluate(config: config, battery: ControllerRig.battery(percent, temperature: temperature),
            previousDecision: previous, hasChargeControl: true, hasDischargeControl: true,
            specialHardwareVerified: true, now: now)
    }

    @Test func heatThatStartedOnBatteryStillHoldsTheAdapterAfterPlugging() {
        let rig = ControllerRig(chargeControl: false)
        rig.step(limitModeWithHeatProtection(), ControllerRig.battery(60, plugged: false, temperature: 45))
        rig.step(limitModeWithHeatProtection(), ControllerRig.battery(60, temperature: 45))
        #expect(!rig.hardware.adapterConnected)
    }

    @Test func heatHoldsTheAdapterOnceDisconnectingIsAllowedAgain() {
        let rig = ControllerRig(chargeControl: false)
        rig.allowsAdapterDisconnect = false
        rig.step(limitModeWithHeatProtection(), ControllerRig.battery(60, temperature: 45))
        #expect(rig.hardware.adapterConnected)
        rig.allowsAdapterDisconnect = true
        rig.step(limitModeWithHeatProtection(), ControllerRig.battery(60, temperature: 45))
        #expect(!rig.hardware.adapterConnected)
    }

    @Test func theReserveKeepsTheAdapterConnectedUntilProtectionEnds() {
        let rig = ControllerRig(chargeControl: false)
        let config = limitModeWithHeatProtection()
        rig.step(config, ControllerRig.battery(60, temperature: 45))
        #expect(!rig.hardware.adapterConnected)
        // macOS meldet das selbst getrennte Netzteil als „nicht angesteckt“.
        for percent in [20, 22, 25] {
            rig.step(config, ControllerRig.battery(percent, plugged: percent != 20, temperature: 45))
            #expect(rig.hardware.adapterConnected, "bei \(percent) %")
        }
    }

    @Test func chargingResumesAfterTheBatteryWarmsUp() {
        let rig = ControllerRig()
        rig.step(coldProtection(), ControllerRig.battery(15))
        rig.step(coldProtection(), ControllerRig.battery(40, charging: true))
        rig.step(coldProtection(), ControllerRig.battery(40, temperature: 2))
        #expect(!rig.hardware.chargingEnabled)
        rig.step(coldProtection(), ControllerRig.battery(40, temperature: 15))
        #expect(rig.hardware.chargingEnabled)
    }

    @Test func chargingResumesAfterSleepingWhileCold() {
        let rig = ControllerRig()
        rig.step(coldProtection(), ControllerRig.battery(15))
        rig.step(coldProtection(), ControllerRig.battery(40, charging: true))
        rig.step(coldProtection(), ControllerRig.battery(40, temperature: 2))
        rig.sleep(coldProtection(), ControllerRig.battery(40, temperature: 2))
        rig.wake()
        rig.step(coldProtection(), ControllerRig.battery(40, temperature: 15))
        #expect(rig.hardware.chargingEnabled)
    }

    @Test func holdPlanResumesAfterTheBatteryWarmsUp() {
        let config = plan(.hold, target: 60)
        let cold = evaluate(config, percent: 59, temperature: 2)
        #expect(!cold.chargingEnabled)
        #expect(evaluate(config, percent: 59, temperature: 15, previous: cold).chargingEnabled)
    }

    @Test(arguments: [BGSpecialPlanKind.topUp, .hold])
    func specialPlansDoNotChargeAColdBattery(kind: BGSpecialPlanKind) {
        let decision = evaluate(plan(kind, target: kind == .topUp ? 100 : 60), percent: 40, temperature: 2)
        #expect(!decision.chargingEnabled && decision.coldProtectionActive)
        #expect(decision.updatedSpecialPlan != nil)
    }

    @Test func anExpiredPlanDoesNotReleaseAColdBattery() {
        var config = plan(.topUp, target: 100)
        config.specialChargePlan = BGSpecialChargePlan(kind: .topUp, targetPercent: 100,
            createdAt: now.addingTimeInterval(-7200), expiresAt: now.addingTimeInterval(-3600))
        let decision = evaluate(config, percent: 40, temperature: 2)
        #expect(!decision.chargingEnabled && decision.coldProtectionActive)
        #expect(decision.completedSpecialRequestID != nil)
    }

    @Test func coldDoesNotStopADischargePlan() {
        let decision = evaluate(plan(.discharge, target: 60), percent: 80, temperature: 2)
        #expect(decision.state == .discharging)
    }

    @Test func missingChargeLockMakesTemperatureProtectionIneffectiveInAutoMode() {
        var status = BGStatus()
        var config = BGConfig()
        #expect(!status.temperatureProtectionIneffective(for: config))
        config.heatProtectionCelsius = 40
        #expect(status.temperatureProtectionIneffective(for: config))
        config.heatProtectionCelsius = 0
        config.coldProtectionCelsius = 5
        #expect(status.temperatureProtectionIneffective(for: config))
        config.mode = .systemLimit
        #expect(!status.temperatureProtectionIneffective(for: config))
        config.mode = .auto
        status.smcKeysDetected = ["CHTE"]
        #expect(!status.temperatureProtectionIneffective(for: config))
    }
}
