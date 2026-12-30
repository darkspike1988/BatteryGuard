import Testing
import BatteryGuardShared
@testable import batteryguardd

/// Was die Ladesteuerung tatsächlich an Hardware und macOS-Limit schreibt.
struct ControllerHardwareTests {
    @Test func reachedLimitStopsChargingOnTheHardware() {
        let rig = ControllerRig()
        let decision = rig.step(BGConfig(), ControllerRig.battery(90))
        #expect(decision.state == .holding)
        #expect(!rig.hardware.chargingEnabled && rig.hardware.adapterConnected)
    }

    @Test func rejectedWriteIsNotReportedAsHolding() {
        let rig = ControllerRig()
        rig.hardware.writesSucceed = false
        #expect(rig.step(BGConfig(), ControllerRig.battery(90)).state == .unsupported)
    }

    @Test func sleepKeepsTheReachedLimit() {
        let rig = ControllerRig()
        rig.sleep(BGConfig(), ControllerRig.battery(90))
        #expect(!rig.hardware.chargingEnabled && rig.hardware.adapterConnected)
    }

    @Test func sleepBelowTheLowerLimitReleasesEverything() {
        let rig = ControllerRig()
        rig.step(BGConfig(), ControllerRig.battery(90))
        rig.sleep(BGConfig(), ControllerRig.battery(10))
        #expect(rig.hardware.chargingEnabled && rig.hardware.adapterConnected)
    }

    @Test func limitModeSetsTheSystemLimitAndRestoresTheOriginal() {
        let rig = ControllerRig(chargeControl: false)
        var config = BGConfig()
        config.mode = .systemLimit
        rig.step(config, ControllerRig.battery(70))
        #expect(rig.limit.current == 80)
        config.mode = .native
        rig.step(config, ControllerRig.battery(70))
        #expect(rig.limit.current == 100)
    }
}
