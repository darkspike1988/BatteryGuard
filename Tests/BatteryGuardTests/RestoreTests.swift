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
        var writable = true
        var guardian: ClamshellSleepGuard {
            ClamshellSleepGuard(driver: .init(setSleepDisabled: {
                guard self.writable else { return false }
                self.disabled = $0
                return true
            }, sleepNow: {}, markerExists: { self.marker }, setMarker: { self.marker = $0 }))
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

    @Test func sleepLockMarkerIsOnlyClearedAfterASuccessfulReset() {
        let sleep = SleepState()
        sleep.writable = false
        #expect(!sleep.guardian.recoverAfterCrash(logger: { _ in }))
        #expect(sleep.marker && sleep.disabled)
        sleep.writable = true
        #expect(sleep.guardian.recoverAfterCrash(logger: { _ in }))
        #expect(!sleep.marker && !sleep.disabled)
        // Ohne Marker ist nichts offen.
        sleep.writable = false
        #expect(sleep.guardian.recoverAfterCrash(logger: { _ in }))
    }

    @Test func restoreFailsWhenTheSleepLockStays() {
        let sleep = SleepState()
        sleep.writable = false
        var warnings: [String] = []
        #expect(!restore(FakeChargeHardware(), sleep: sleep, warn: { warnings.append($0) }))
        #expect(sleep.marker && sleep.disabled)
        #expect(warnings.contains { $0.contains("Schlafsperre") })
    }

    /// Das Beenden des Dienstes (SIGTERM bei der Deinstallation) läuft vor `--restore`.
    @Test func failedReleaseKeepsTheMarkerForTheNextAttempt() {
        let sleep = SleepState()
        let guardian = sleep.guardian
        guardian.reconcile(wanted: true, pluggedIn: true, lidClosed: false, dryRun: false, logger: { _ in })
        sleep.writable = false
        guardian.release()
        #expect(sleep.marker && sleep.disabled)
        #expect(guardian.isActive)
    }

    /// Stirbt der Dienst zwischen beiden Schritten, muss die Marker-Datei schon liegen.
    @Test func theMarkerIsWrittenBeforeTheSleepLockAndRemovedIfSettingFails() {
        var marker = false
        var accepts = true
        var markerWhenSet: [Bool] = []
        let guardian = ClamshellSleepGuard(driver: .init(setSleepDisabled: { _ in
            markerWhenSet.append(marker)
            return accepts
        }, sleepNow: {}, markerExists: { marker }, setMarker: { marker = $0 }))
        guardian.reconcile(wanted: true, pluggedIn: true, lidClosed: false, dryRun: false, logger: { _ in })
        #expect(markerWhenSet == [true])
        #expect(marker && guardian.isActive)
        guardian.release()
        accepts = false
        guardian.reconcile(wanted: true, pluggedIn: true, lidClosed: false, dryRun: false, logger: { _ in })
        #expect(!marker && !guardian.isActive)
    }

    @Test(arguments: [true, false])
    func aFailedReleaseIsNotLoggedAsSuccessAndRetriedOnALaterTick(pluggedIn: Bool) {
        let sleep = SleepState()
        let guardian = sleep.guardian
        var messages: [String] = []
        func tick(wanted: Bool, pluggedIn: Bool) {
            guardian.reconcile(wanted: wanted, pluggedIn: pluggedIn, lidClosed: true, dryRun: false,
                               logger: { messages.append($0) })
        }
        tick(wanted: true, pluggedIn: true)
        sleep.writable = false
        messages = []
        tick(wanted: false, pluggedIn: pluggedIn)
        #expect(messages == ["Schlafsperre konnte nicht aufgehoben werden."])
        #expect(sleep.marker && sleep.disabled)
        sleep.writable = true
        tick(wanted: false, pluggedIn: pluggedIn)
        #expect(!sleep.marker && !sleep.disabled && !guardian.isActive)
        #expect(messages.contains("Schlafsperre aufgehoben."))
    }

    @Test func aFailedRecoveryAtStartIsRetriedOnALaterTick() {
        let sleep = SleepState()
        sleep.writable = false
        let guardian = sleep.guardian
        #expect(!guardian.recoverAfterCrash(logger: { _ in }))
        sleep.writable = true
        guardian.reconcile(wanted: false, pluggedIn: true, lidClosed: false, dryRun: false, logger: { _ in })
        #expect(!sleep.marker && !sleep.disabled)
    }

    @Test func restoreFailsWhilePowerModesArePending() {
        let power = PowerState()
        power.applySucceeds = false
        #expect(!restore(FakeChargeHardware(), power: power))
        #expect(power.saved != nil)
    }
}
