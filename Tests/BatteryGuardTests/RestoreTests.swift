import Testing
@testable import batteryguardd

/// `--restore` und die Kommandozeile des Dienstes, ohne echte Hardware.
struct RestoreTests {
    private final class PowerState {
        var saved: [PowerModeController.Source: PowerModeController.Level]? = [.battery: .automatic, .adapter: .automatic]
        var applySucceeds = true
        var driver: PowerModeController.Driver {
            PowerModeController.Driver(supportsPowerMode: { false }, apply: { _, _, _ in self.applySucceeds },
                                       loadSaved: { self.saved }, save: { self.saved = $0 })
        }
    }

    /// Eine vom Dienst hinterlassene Schlafsperre samt Marker-Datei.
    private final class SleepState {
        var marker = true
        var disabled = true
        var guardian: ClamshellSleepGuard {
            ClamshellSleepGuard(driver: .init(setSleepDisabled: { self.disabled = $0; return true }, sleepNow: {},
                                              markerExists: { self.marker }, setMarker: { self.marker = $0 }))
        }
    }

    private func restore(_ hardware: FakeChargeHardware?, power: PowerState = PowerState(),
                         sleep: SleepState = SleepState(), warn: (String) -> Void = { _ in }) -> Bool {
        BGDaemonRestore.run(hardware: hardware, sleepGuard: sleep.guardian,
                            powerMode: PowerModeController(driver: power.driver), log: { _ in }, warn: warn)
    }

    private func blockedHardware() -> FakeChargeHardware {
        let hardware = FakeChargeHardware()
        hardware.chargingEnabled = false
        hardware.adapterConnected = false
        return hardware
    }

    @Test func restoreReportsPendingWhenApplyFails() {
        let power = PowerState()
        power.applySucceeds = false
        let controller = PowerModeController(driver: power.driver)
        #expect(!controller.restoreSaved(dryRun: false, logger: { _ in }))
        #expect(controller.hasSavedLevels)
        power.applySucceeds = true
        #expect(controller.restoreSaved(dryRun: false, logger: { _ in }))
        #expect(!controller.hasSavedLevels)
    }

    @Test func unknownOptionIsReported() {
        #expect(BGDaemonArguments.unknownOption(in: ["d", "--restor"]) == "--restor")
        #expect(BGDaemonArguments.unknownOption(in: ["d", "restore"]) == "restore")
        #expect(BGDaemonArguments.unknownOption(in: ["d", "--dump-keys", "--restor"]) == "--restor")
        #expect(BGDaemonArguments.unknownOption(in: ["d"]) == nil)
        #expect(BGDaemonArguments.unknownOption(in: ["d", "--dry-run"]) == nil)
        #expect(BGDaemonArguments.unknownOption(in: ["d", "--dump-keys", "B0"]) == nil)
        for option in ["--check-config-service", "--restore-system-limit", "--once", "--restore"] {
            #expect(BGDaemonArguments.unknownOption(in: ["d", option]) == nil)
        }
    }

    @Test func restoreUndoesSwitchesSleepLockAndPowerModes() {
        let hardware = blockedHardware()
        let power = PowerState(), sleep = SleepState()
        #expect(restore(hardware, power: power, sleep: sleep))
        #expect(hardware.chargingEnabled && hardware.adapterConnected)
        #expect(!sleep.disabled && !sleep.marker)
        #expect(power.saved == nil)
    }

    @Test func failedLEDWriteAloneIsOnlyAWarning() {
        let hardware = blockedHardware()
        hardware.hasMagSafeLED = true
        hardware.ledWritesSucceed = false
        var warnings: [String] = []
        #expect(restore(hardware, warn: { warnings.append($0) }))
        #expect(hardware.chargingEnabled && hardware.adapterConnected)
        #expect(warnings.count == 1 && warnings.first?.contains("MagSafe") == true)
    }

    @Test func restoreFailsWhenTheSwitchesCannotBeWritten() {
        let hardware = blockedHardware()
        hardware.writesSucceed = false
        #expect(!restore(hardware))
    }

    @Test func restoreFailsWithoutSMCButStillUndoesTheRest() {
        let power = PowerState(), sleep = SleepState()
        #expect(!restore(nil, power: power, sleep: sleep))
        #expect(!sleep.disabled && !sleep.marker)
        #expect(power.saved == nil)
    }

    @Test func restoreFailsWhilePowerModesArePending() {
        let power = PowerState()
        power.applySucceeds = false
        #expect(!restore(FakeChargeHardware(), power: power))
        #expect(power.saved != nil)
    }
}
