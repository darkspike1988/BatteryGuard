import Testing
import BatteryGuardShared
@testable import batteryguardd

/// Fehler rund um Schlaf und Aufwachen.
struct SleepFixTests {
    func limitModeStoppingInSleep(upper: Int) -> BGConfig {
        var config = BGConfig()
        config.mode = .systemLimit
        config.upperLimit = upper
        config.lowerLimit = upper - 5
        config.stopChargingWhenSleeping = true
        return config
    }

    @Test func sleepNeverRaisesTheSystemLimitAboveTheTarget() {
        let rig = ControllerRig(chargeControl: false)
        let config = limitModeStoppingInSleep(upper: 80)
        rig.step(config, ControllerRig.battery(83))
        rig.sleep(config, ControllerRig.battery(83))
        #expect(rig.limit.current == 80)
    }

    @Test(arguments: [(upper: 90, percent: 45, expected: 45), (upper: 60, percent: 70, expected: 60)])
    func sleepWithDirectLimitsHoldsTheLevelButNotAboveTheTarget(upper: Int, percent: Int, expected: Int) {
        let rig = ControllerRig(chargeControl: false)
        var config = limitModeStoppingInSleep(upper: upper)
        config.allowLimitsBelowSystemMinimum = true
        rig.sleep(config, ControllerRig.battery(percent))
        #expect(rig.limit.current == expected)
    }

    @Test func dischargingDoesNotTurnIntoChargingDuringSleep() {
        let rig = ControllerRig()
        var config = BGConfig()
        config.activeDischargeAboveUpper = true
        rig.step(config, ControllerRig.battery(95))
        #expect(!rig.hardware.adapterConnected)
        // macOS meldet das selbst getrennte Netzteil als „nicht angesteckt“.
        rig.sleep(config, ControllerRig.battery(95, plugged: false))
        #expect(!rig.hardware.chargingEnabled && rig.hardware.adapterConnected)
    }

    @Test func sleepReconnectsAnAdapterThatTemperatureProtectionDisconnected() {
        let rig = ControllerRig(chargeControl: false)
        var config = limitModeStoppingInSleep(upper: 80)
        config.heatProtectionCelsius = 40
        rig.step(config, ControllerRig.battery(60, temperature: 45))
        #expect(!rig.hardware.adapterConnected)
        // Kurz nach dem Trennen kann macOS das Netzteil noch als angesteckt melden.
        rig.sleep(config, ControllerRig.battery(60, temperature: 45))
        #expect(rig.hardware.adapterConnected)
    }

    @Test func sleepUsesTheDesktopProfileLikeTheTick() {
        let rig = ControllerRig()
        rig.externalDisplayConnected = true
        var config = BGConfig()
        config.lowerLimit = 75
        config.upperLimit = 80
        config.desktopProfileEnabled = true
        config.desktopProfile = .desk // 45–50 %
        rig.sleep(config, ControllerRig.battery(50))
        #expect(!rig.hardware.chargingEnabled)
    }

    @Test func sleepUsesTheDesktopProfileForTheSystemLimit() {
        let rig = ControllerRig(chargeControl: false)
        rig.externalDisplayConnected = true
        var config = limitModeStoppingInSleep(upper: 90)
        config.desktopProfileEnabled = true
        config.desktopProfile = .everyday // 75–80 %
        rig.sleep(config, ControllerRig.battery(88))
        #expect(rig.limit.current == 80)
    }

    @Test(arguments: [25.0, 45.0])
    func sleepKeepsTheLowestStepWhenHot(temperatureAtLastTick: Double) {
        let rig = ControllerRig(chargeControl: false, dischargeControl: false)
        var config = limitModeStoppingInSleep(upper: 90)
        config.heatProtectionCelsius = 40
        rig.step(config, ControllerRig.battery(84, temperature: temperatureAtLastTick))
        rig.sleep(config, ControllerRig.battery(84, temperature: 45))
        #expect(rig.limit.current == 80)
    }

    @Test func sleepDoesNotRaiseAValueThatHeatProtectionHolds() {
        let rig = ControllerRig(chargeControl: false, dischargeControl: false)
        var config = limitModeStoppingInSleep(upper: 90)
        config.allowLimitsBelowSystemMinimum = true
        config.heatProtectionCelsius = 40
        rig.step(config, ControllerRig.battery(60, temperature: 45))
        rig.sleep(config, ControllerRig.battery(63, temperature: 45))
        #expect(rig.limit.current == 60)
    }

    @Test func sleepKeepsTheChargeLockWhileHotInMacOSLimitMode() {
        let rig = ControllerRig()
        var config = BGConfig()
        config.mode = .systemLimit
        config.heatProtectionCelsius = 40
        rig.step(config, ControllerRig.battery(60, temperature: 45))
        rig.sleep(config, ControllerRig.battery(60, plugged: false, temperature: 45))
        #expect(!rig.hardware.chargingEnabled && rig.hardware.adapterConnected)
    }

    @Test(arguments: [(percent: 40, temperature: 45.0), (percent: 82, temperature: 25.0)])
    func sleepOnBatteryPowerDoesNotLockChargingForTheNight(percent: Int, temperature: Double) {
        let rig = ControllerRig()
        var config = BGConfig()
        config.heatProtectionCelsius = 40
        rig.sleep(config, ControllerRig.battery(percent, plugged: false, temperature: temperature))
        #expect(rig.hardware.chargingEnabled)
    }

    @Test func raisingTheTargetBeforeSleepDoesNotStartChargingDuringDischarge() {
        let rig = ControllerRig()
        var config = BGConfig()
        config.activeDischargeAboveUpper = true
        rig.step(config, ControllerRig.battery(85))
        #expect(!rig.hardware.adapterConnected)
        config.upperLimit = 90
        rig.sleep(config, ControllerRig.battery(85, plugged: false))
        #expect(!rig.hardware.chargingEnabled && rig.hardware.adapterConnected)
    }

    @Test(arguments: [(lidClosed: true, percent: 95), (lidClosed: false, percent: 80)])
    func dischargeStaysLockedWhenTheAdapterIsReconnectedJustBeforeSleep(lidClosed: Bool, percent: Int) {
        let rig = ControllerRig()
        var config = BGConfig()
        config.activeDischargeAboveUpper = true
        rig.step(config, ControllerRig.battery(95))
        #expect(!rig.hardware.adapterConnected)
        // Deckel zu oder Ziel erreicht: Der Takt verbindet wieder, macOS meldet noch „nicht angesteckt“.
        rig.allowsAdapterDisconnect = !lidClosed
        rig.step(config, ControllerRig.battery(percent, plugged: false))
        #expect(rig.hardware.adapterConnected)
        rig.sleep(config, ControllerRig.battery(percent, plugged: false))
        #expect(!rig.hardware.chargingEnabled && rig.hardware.adapterConnected)
    }

    @Test func chargingResumesAfterSleepBetweenTheLimits() {
        let rig = ControllerRig()
        rig.step(BGConfig(), ControllerRig.battery(15))
        rig.step(BGConfig(), ControllerRig.battery(40, charging: true))
        rig.sleep(BGConfig(), ControllerRig.battery(40, charging: true))
        #expect(!rig.hardware.chargingEnabled)
        rig.wake()
        rig.step(BGConfig(), ControllerRig.battery(40))
        #expect(rig.hardware.chargingEnabled)
    }

    @Test func holdingStaysHoldingAfterSleep() {
        let rig = ControllerRig()
        rig.step(BGConfig(), ControllerRig.battery(90))
        rig.sleep(BGConfig(), ControllerRig.battery(70))
        rig.wake()
        rig.step(BGConfig(), ControllerRig.battery(70))
        #expect(!rig.hardware.chargingEnabled)
    }

    @Test(arguments: [45.0, 2.0])
    func sleepBlocksChargingWhileTooHotOrTooColdBelowTheLowerLimit(temperature: Double) {
        let rig = ControllerRig()
        var config = BGConfig()
        config.lowerLimit = 50
        config.heatProtectionCelsius = 40
        config.coldProtectionCelsius = 5
        rig.sleep(config, ControllerRig.battery(35, temperature: temperature))
        #expect(!rig.hardware.chargingEnabled)
    }

    @Test func sleepStillChargesAnAlmostEmptyBatteryWhenHot() {
        let rig = ControllerRig()
        var config = BGConfig()
        config.heatProtectionCelsius = 40
        rig.sleep(config, ControllerRig.battery(10, temperature: 45))
        #expect(rig.hardware.chargingEnabled)
    }
}
