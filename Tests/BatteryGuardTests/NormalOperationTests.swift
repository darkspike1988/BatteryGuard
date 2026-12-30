import Foundation
import ServiceManagement
import Testing
import BatteryGuardShared
@testable import BatteryGuard
@testable import batteryguardd

/// Nachbildung von AppleSMC unterhalb von `SMCClient`: Register, Abfragefehler, Erreichbarkeit.
private final class FakeSMC {
    var registers: [String: [UInt8]]
    var reachable = true
    /// Abfragen dieser Schlüssel scheitern: mit `failureCode` als SMC-Ergebnis, sonst als IOKit-Fehler.
    var failing: Set<String> = []
    var failureCode: UInt8?
    /// Schlüssel, deren Zugriffe die Firmware auch root verweigert (IOKit, nicht SMC-Ergebnis).
    var notPrivileged: Set<String> = []
    var calls = 0
    var writes = 0

    init(_ registers: [String: [UInt8]]) { self.registers = registers }

    var transport: SMCClient.Transport {
        SMCClient.Transport(open: { self.reachable ? 1 : nil }, close: { _ in }, call: { _, input, output in
            self.calls += 1
            let name = String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: input.key >> $0) },
                              as: UTF8.self)
            if self.notPrivileged.contains(name) { return SMCClient.notPrivileged }
            if self.failing.contains(name) {
                guard let code = self.failureCode else { return KERN_FAILURE }
                output.result = code
                return KERN_SUCCESS
            }
            guard let value = self.registers[name] else { output.result = 0x84; return KERN_SUCCESS }
            switch input.data8 {
            case 9: output.keyInfo.dataSize = UInt32(value.count)
            case 5: withUnsafeMutableBytes(of: &output.bytes) { $0.copyBytes(from: value) }
            case 6:
                self.writes += 1
                self.registers[name] = withUnsafeBytes(of: input.bytes) { Array($0.prefix(value.count)) }
            default: return KERN_FAILURE
            }
            return KERN_SUCCESS
        })
    }
}

/// „Alles auf Normalbetrieb“ und die Warnung vor anderen Ladeprogrammen.
@MainActor
struct NormalOperationTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// Alles eingeschaltet, womit B-Guard ins Laden oder in die Energiemodi eingreifen kann.
    private func busyConfig() throws -> BGConfig {
        var config = BGConfig()
        config.enabled = true
        config.lowerLimit = 55
        config.upperLimit = 65
        config.heatProtectionCelsius = 38
        config.coldProtectionCelsius = 7
        config.desktopProfileEnabled = true
        config.desktopProfile = .everyday
        config.chargeToFullOnce = true
        config.fullChargeUntil = now.addingTimeInterval(3600)
        config.fullChargeRequestID = UUID()
        config.specialChargePlan = BGSpecialChargePlan(kind: .discharge, targetPercent: 50,
            createdAt: now, expiresAt: now.addingTimeInterval(3600))
        config.travelReadyAt = now.addingTimeInterval(7200)
        config.travelRequestID = UUID()
        config.pauseUntil = now.addingTimeInterval(600)
        config.manualOverrideUntil = now.addingTimeInterval(600)
        config.awakeUntilLimitUntil = now.addingTimeInterval(600)
        config.lowPowerModeRule = .onBattery
        config.lowPowerModeOnBattery = true
        config.highPowerModeRule = .onAdapter
        config.magsafeLedOff = true
        config.scheduledTasks = [try task(), try task()]
        return config
    }

    private func task() throws -> BGScheduledTask {
        BGScheduledTask(schedule: try ScheduledRule(id: UUID(), name: "Test", timeZoneIdentifier: "UTC",
            startsAt: now, recurrence: .daily), enabled: true, action: BGScheduledAction(kind: .topUp))
    }

    private func temporaryConfig(_ config: BGConfig) throws -> (directory: URL, url: URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("config.json")
        try write(config, to: url)
        return (directory, url)
    }

    private func write(_ config: BGConfig, to url: URL) throws {
        try BGJSON.encoder().encode(config).write(to: url)
    }

    // MARK: - Konfiguration

    @Test func normalOperationTurnsEverythingOff() throws {
        let off = try busyConfig().restoredToNormal()
        #expect(!off.enabled)
        #expect(!off.chargeToFullOnce)
        #expect(off.fullChargeUntil == nil && off.fullChargeRequestID == nil)
        #expect(off.specialChargePlan == nil)
        #expect(off.travelReadyAt == nil && off.travelRequestID == nil)
        #expect(off.pauseUntil == nil)
        #expect(off.manualOverrideUntil == nil)
        #expect(off.awakeUntilLimitUntil == nil)
        #expect(off.lowPowerModeRule == .off && !off.lowPowerModeOnBattery)
        #expect(off.highPowerModeRule == .off)
        #expect(!off.magsafeLedOff)
        #expect(off.scheduledTasks.allSatisfy { !$0.enabled })
    }

    @Test func normalOperationKeepsLimitsAndTasks() throws {
        let busy = try busyConfig()
        #expect(ScheduleRunner.needsEvaluation(config: busy, now: now))
        let off = busy.restoredToNormal()
        #expect(off.lowerLimit == 55 && off.upperLimit == 65)
        #expect(off.mode == busy.mode && off.heatProtectionCelsius == 38 && off.coldProtectionCelsius == 7)
        #expect(off.desktopProfileEnabled && off.desktopProfile == .everyday)
        #expect(off.scheduledTasks.map(\.id) == busy.scheduledTasks.map(\.id))
        #expect(off.scheduledTasks.map(\.action) == busy.scheduledTasks.map(\.action))
        #expect(!ScheduleRunner.needsEvaluation(config: off, now: now))
    }

    @Test func normalOperationStaysOffWithAnExternalDisplay() throws {
        let off = try busyConfig().restoredToNormal()
        let resolved = BGDesktopProfileRule.resolve(config: off, externalDisplay: true, now: now)
        #expect(!resolved.active)
        #expect(!resolved.config.enabled)
        // Gegenprobe: Nur „Schutz aus“ hält das Monitorprofil zurück.
        var on = off; on.enabled = true
        #expect(BGDesktopProfileRule.resolve(config: on, externalDisplay: true, now: now).active)
    }

    // MARK: - Aktion

    @Test func theActionWorksInEveryModeAndAcceptsNoParameters() throws {
        for mode in BGMode.allCases {
            var config = try busyConfig(); config.mode = mode
            let result = try BGChargingActionRequest(action: .normalOperation).applying(to: config, at: now)
            #expect(result == config.restoredToNormal(), "\(mode)")
        }
        #expect(throws: BGChargingActionError.self) {
            try BGJSON.decoder().decode(BGChargingActionRequest.self,
                from: Data(#"{"action":"normal-operation","enabled":true}"#.utf8))
        }
    }

    @Test func normalOperationSurvivesTheDaemonMerge() throws {
        // Zeitplan, Sonderplan und Wachhalten stehen nur im gespeicherten Stand, nicht in dem der App.
        let (directory, url) = try temporaryConfig(try busyConfig())
        defer { try? FileManager.default.removeItem(at: directory) }
        let saved = try ConfigServer.apply(BGConfigRequest(action: .init(action: .normalOperation)),
            peerUID: 501, consoleUID: 501, configURL: url, managedPolicy: { nil })
        for config in [saved, try BGConfigFile.read(at: url)] {
            #expect(!config.enabled)
            #expect(config.specialChargePlan == nil && config.awakeUntilLimitUntil == nil)
            #expect(config.manualOverrideUntil == nil)
            #expect(config.scheduledTasks.count == 2 && config.scheduledTasks.allSatisfy { !$0.enabled })
        }
    }

    @Test func aLockedPolicyRejectsNormalOperationWithoutWriting() throws {
        let (directory, url) = try temporaryConfig(try busyConfig())
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try Data(contentsOf: url)
        #expect(throws: BGConfigIPCError.self) {
            try ConfigServer.apply(BGConfigRequest(action: .init(action: .normalOperation)),
                peerUID: 501, consoleUID: 501, configURL: url,
                managedPolicy: { BGManagedPolicy(lockSettings: true) })
        }
        #expect(try Data(contentsOf: url) == original)
    }

    // MARK: - App

    @Test func restoreNormalOperationSavesImmediatelyAndKeepsPendingEdits() throws {
        let (directory, url) = try temporaryConfig(try busyConfig())
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(configURL: url)
        store.config.upperLimit = 90
        #expect(store.restoreNormalOperation() == nil)
        let saved = try BGConfigFile.read(at: url)
        #expect(!saved.enabled && saved.upperLimit == 90)
        #expect(saved.scheduledTasks.allSatisfy { !$0.enabled })
        #expect(!store.config.enabled && !store.hasUnsavedChanges)
    }

    @Test func aForcedProtectionPolicyIsReportedInsteadOfSuccess() throws {
        let (directory, url) = try temporaryConfig(try busyConfig())
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(configURL: url)
        #expect(store.restoreNormalOperation(policy: BGManagedPolicy(protectionEnabled: true)) != nil)
    }

    @Test func aFailedSaveIsReportedInsteadOfSuccess() throws {
        let (directory, url) = try temporaryConfig(try busyConfig())
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(configURL: url)
        try FileManager.default.removeItem(at: url)
        // Ein Ordner am Dateipfad lässt das Schreiben sicher scheitern, auch als root.
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        #expect(store.restoreNormalOperation() != nil)
        #expect(store.hasWriteError)
    }

    @Test func wifiRulesDoNotReenableProtection() throws {
        let off = try busyConfig().restoredToNormal()
        let (directory, url) = try temporaryConfig(off)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(configURL: url)
        let before = try Data(contentsOf: url)
        // true: Der Netzwechsel gilt als gesehen, die Regel wird nicht alle 10 s wiederholt.
        #expect(NetworkRuleMonitor.applyRule(.desk, to: store))
        #expect(try Data(contentsOf: url) == before)
        #expect(!store.config.enabled)

        try write(BGConfig(), to: url)
        store.loadConfig()
        #expect(NetworkRuleMonitor.applyRule(.desk, to: store))
        #expect(try BGConfigFile.read(at: url).upperLimit == 50)

        // Ein anderer Schreiber hat den Schutz ausgeschaltet, die App zeigt noch den alten Stand.
        try write(off, to: url)
        #expect(NetworkRuleMonitor.applyRule(.mobile, to: store))
        #expect(try BGConfigFile.read(at: url) == off)

        // Eine laufende Sonderaktion bleibt; die Regel wird später erneut versucht.
        var planned = BGConfig()
        planned.specialChargePlan = BGSpecialChargePlan(kind: .topUp, targetPercent: 100,
            createdAt: now, expiresAt: now.addingTimeInterval(3600))
        try write(planned, to: url)
        store.loadConfig()
        #expect(!NetworkRuleMonitor.applyRule(.desk, to: store))
        #expect(try BGConfigFile.read(at: url).specialChargePlan != nil)
    }

    // MARK: - Was der Dienst meldet

    private func released(_ decision: ControllerDecision, _ powerMode: PowerModeController = PowerModeController(
        driver: .init(supportsPowerMode: { false }, apply: { _, _, _ in true })), files: Set<String> = []) -> Bool {
        BGRelease.releasedAll(decision: decision, powerMode: powerMode, fileExists: { files.contains($0) })
    }

    @Test func theDaemonReportsReleasedOnlyAfterEveryWriteSucceeded() {
        let rig = ControllerRig()
        var config = BGConfig()
        let battery = ControllerRig.battery(90)
        #expect(!released(rig.step(config, battery)))
        #expect(!rig.hardware.chargingEnabled)
        // Pause ist kein ausgeschalteter Schutz.
        var paused = config; paused.pauseUntil = Date().addingTimeInterval(600)
        #expect(!released(rig.step(paused, battery)))
        rig.step(config, battery)

        config.enabled = false
        rig.hardware.writesSucceed = false
        #expect(!released(rig.step(config, battery)))
        rig.hardware.writesSucceed = true
        #expect(released(rig.step(config, battery)))
        // Auch ohne erneutes Schreiben gilt der Stand weiter.
        #expect(released(rig.step(config, battery)))
    }

    @Test func nothingToWriteStillCountsAsReleased() {
        var off = BGConfig(); off.enabled = false
        var unknown = ControllerRig.battery(50); unknown.percentAvailable = false
        for mode in BGMode.allCases {
            var config = off; config.mode = mode
            #expect(released(ControllerRig().step(config, ControllerRig.battery(50))), "\(mode)")
            #expect(released(ControllerRig().step(config, unknown)), "\(mode), Ladestand unbekannt")
        }
        #expect(released(ControllerRig(chargeControl: false, dischargeControl: false)
            .step(off, ControllerRig.battery(50))))
        // Probelauf: nichts wurde wirklich geprüft.
        let dry = ControllerRig().controller.step(config: off, battery: ControllerRig.battery(50), dryRun: true,
            desktop: .init(externalDisplayConnected: false, lidClosed: false, allowsAdapterDisconnect: true))
        #expect(!released(dry))
    }

    @Test func aFailedSystemLimitRestoreIsNotReleased() {
        let rig = ControllerRig(chargeControl: false, dischargeControl: false)
        var config = BGConfig(); config.mode = .systemLimit
        rig.step(config, ControllerRig.battery(50))
        #expect(rig.limit.current != 100)
        config.enabled = false
        rig.limit.accepts = false
        #expect(!released(rig.step(config, ControllerRig.battery(50))))
        rig.limit.accepts = true
        #expect(released(rig.step(config, ControllerRig.battery(50))))
    }

    @Test func openRecordsAreNeverReleased() {
        var off = BGConfig(); off.enabled = false
        let decision = ControllerRig().step(off, ControllerRig.battery(50))
        for record in BGOpenRecord.allCases {
            #expect(!released(decision, files: [record.path]), "\(record)")
        }
    }

    /// Ohne gesicherten Vorwert bleibt nach einem gescheiterten Zurücksetzen keine Datei als Spur.
    @Test func aFailedPowerModeResetIsRetriedAndNotReleased() {
        final class Recorder: @unchecked Sendable { var succeeds = true; var writes = 0 }
        let recorder = Recorder()
        let powerMode = PowerModeController(driver: .init(supportsPowerMode: { false },
            apply: { _, _, _ in recorder.writes += 1; return recorder.succeeds }))
        var off = BGConfig(); off.enabled = false
        let decision = ControllerRig().step(off, ControllerRig.battery(50))
        var rules = BGConfig(); rules.lowPowerModeRule = .always
        powerMode.reconcile(config: rules, dryRun: false, logger: { _ in })
        #expect(!released(decision, powerMode))
        recorder.succeeds = false
        powerMode.reconcile(config: off, dryRun: false, logger: { _ in })
        #expect(!released(decision, powerMode))
        recorder.succeeds = true
        let before = recorder.writes
        powerMode.reconcile(config: off, dryRun: false, logger: { _ in })
        #expect(recorder.writes == before + 2)
        #expect(released(decision, powerMode))
    }

    /// Nach halb gescheitertem Zurücksetzen muss dieselbe Regel wieder geschrieben werden.
    @Test(arguments: [false, true])
    func theSameRuleIsAppliedAgainAfterAPartlyFailedReset(saved: Bool) {
        final class Recorder: @unchecked Sendable {
            var adapterFails = false
            var levels: [PowerModeController.Source: PowerModeController.Level] = [:]
        }
        let recorder = Recorder()
        let powerMode = PowerModeController(driver: .init(supportsPowerMode: { false }, apply: { source, level, _ in
            if source == .adapter && recorder.adapterFails { return false }
            recorder.levels[source] = level
            return true
        }, loadSaved: { saved ? [.battery: .automatic, .adapter: .automatic] : nil }))
        var rules = BGConfig(); rules.lowPowerModeRule = .always
        powerMode.reconcile(config: rules, dryRun: false, logger: { _ in })
        recorder.adapterFails = true
        powerMode.reconcile(config: BGConfig(), dryRun: false, logger: { _ in })
        #expect(recorder.levels == [.battery: .automatic, .adapter: .low])
        #expect(!powerMode.isReleased)
        recorder.adapterFails = false
        powerMode.reconcile(config: rules, dryRun: false, logger: { _ in })
        #expect(recorder.levels == [.battery: .low, .adapter: .low])
    }

    /// Scheitert anfangs eine Abfrage, fehlt dieser Schalter beim ersten Schreiben.
    @Test func switchesKnownOnlyLaterAreAllWrittenOnTheNextTick() {
        let fake = FakeSMC(["CH0B": [0], "CH0C": [0]])
        fake.failing = ["CH0C"]
        let controller = BatteryController(smc: SMCClient(transport: fake.transport),
            systemLimit: SystemChargeLimitController(
                driver: .init(availableLimits: { nil }, currentLimit: { nil }, setLimit: { _ in false }),
                ownershipPath: "/nonexistent/system-limit-original.json"))
        func step() {
            _ = controller.step(config: BGConfig(), battery: ControllerRig.battery(90), dryRun: false,
                desktop: .init(externalDisplayConnected: false, lidClosed: false, allowsAdapterDisconnect: true))
        }
        step()
        #expect(fake.registers["CH0B"] == [2] && fake.registers["CH0C"] == [0])
        fake.failing = []
        step()
        #expect(fake.registers["CH0C"] == [2])
        // Danach wieder kein Schreiben ohne Änderung.
        let writes = fake.writes
        step()
        #expect(fake.writes == writes)
    }

    @Test func recordPathsMatchTheirWritersAndTheUninstallScript() throws {
        #expect(SystemChargeLimitController.defaultOwnershipPath == BGOpenRecord.systemLimit.path)
        #expect(ClamshellSleepGuard.Driver.markerPath == BGOpenRecord.sleepDisabled.path)
        let script = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/uninstall-daemon.sh"), encoding: .utf8)
        for record in BGOpenRecord.allCases {
            #expect(script.contains(record.rawValue), "\(record)")
        }
    }

    // MARK: - AppleSMC nicht erreichbar

    /// Nicht zu verwechseln mit „kein Schalter vorhanden“: Ohne Antwort sieht es nur so aus.
    @Test func unreachableHardwareIsNeverReleased() {
        var off = BGConfig(); off.enabled = false
        for mode in BGMode.allCases {
            var config = off; config.mode = mode
            let rig = ControllerRig(chargeControl: false, dischargeControl: false)
            rig.hardware.switchesKnown = false
            #expect(!released(rig.step(config, ControllerRig.battery(50))), "\(mode)")
            rig.hardware.switchesKnown = true
            #expect(released(rig.step(config, ControllerRig.battery(50))), "\(mode)")
        }
    }

    @Test func unreachableAppleSMCProvesNothingAndCachesNothing() {
        let fake = FakeSMC(["CHTE": [0, 0, 0, 0], "CHIE": [0]])
        fake.reachable = false
        let smc = SMCClient(transport: fake.transport)
        #expect(!smc.switchesKnown)
        #expect(!smc.hasChargeControl && !smc.hasDischargeControl)
        fake.reachable = true
        #expect(smc.hasChargeControl && smc.hasDischargeControl)
        #expect(smc.switchesKnown)
    }

    /// IOKit-Fehler (nil) und SMC-Fehler außer „nicht gefunden“, etwa eine Kollision auf dem Bus.
    @Test func aFailedKeyQueryIsNotCachedAsAbsent() {
        for code: UInt8? in [nil, 0x01, 0x80] {
            let fake = FakeSMC(["CHTE": [0, 0, 0, 0]])
            fake.failing = ["CHTE"]
            fake.failureCode = code
            let smc = SMCClient(transport: fake.transport)
            #expect(!smc.hasChargeControl, "\(String(describing: code))")
            #expect(!smc.switchesKnown, "\(String(describing: code))")
            fake.failing = []
            #expect(smc.hasChargeControl, "\(String(describing: code))")
            #expect(smc.switchesKnown, "\(String(describing: code))")
        }
    }

    @Test func aMissingKeyIsADefiniteAnswerAskedOnce() {
        let fake = FakeSMC([:])
        let smc = SMCClient(transport: fake.transport)
        #expect(smc.switchesKnown)
        #expect(!smc.hasChargeControl && !smc.hasDischargeControl)
        let calls = fake.calls
        _ = smc.chargeCapability()
        #expect(smc.switchesKnown)
        #expect(fake.calls == calls)
    }

    /// Schlüsselbild der Zielhardware: Ladesperre und CH0I fehlen, CH0J verweigert die Firmware.
    @Test func aBlockedKeyQueryIsADefiniteAnswerAndNormalOperationGetsConfirmed() {
        let fake = FakeSMC(["CHIE": [0], "ACLC": [0]])
        fake.notPrivileged = ["CH0J"]
        let smc = SMCClient(transport: fake.transport)
        #expect(smc.switchesKnown)
        #expect(smc.hasDischargeControl && !smc.hasChargeControl)
        #expect(!smc.keyExists("CH0J"))
        #expect(smc.chargeCapability().keys["CH0J"] == .blocked)
        // Der gespeicherte Fähigkeitsstand bleibt, sonst käme eine falsche Änderungsmeldung.
        #expect(smc.detectSupportedKeys() == ["CHIE"])
        let calls = fake.calls
        #expect(smc.switchesKnown && !smc.keyExists("CH0J"))
        #expect(fake.calls == calls)

        let controller = BatteryController(smc: smc,
            systemLimit: SystemChargeLimitController(
                driver: .init(availableLimits: { nil }, currentLimit: { nil }, setLimit: { _ in false }),
                ownershipPath: "/nonexistent/system-limit-original.json"))
        var off = BGConfig(); off.enabled = false
        let decision = controller.step(config: off, battery: ControllerRig.battery(50), dryRun: false,
            desktop: .init(externalDisplayConnected: false, lidClosed: false, allowsAdapterDisconnect: true))
        #expect(released(decision))
    }

    /// Der Schreibtest läuft je Schlüssel nur einmal, auch wenn eine andere Abfrage dauerhaft scheitert.
    @Test func answeredKeysAreNotProbedAgain() {
        let fake = FakeSMC(["CHTE": [0, 0, 0, 0]])
        fake.failing = ["CH0B"]
        let smc = SMCClient(transport: fake.transport)
        #expect(smc.hasChargeControl)
        #expect(smc.hasChargeControl)
        #expect(fake.writes == 1)
    }

    @Test func aRestartedDaemonWithoutAppleSMCNeverReportsReleased() {
        let fake = FakeSMC(["CHTE": [1, 0, 0, 0]])
        fake.reachable = false
        let controller = BatteryController(smc: SMCClient(transport: fake.transport),
            systemLimit: SystemChargeLimitController(
                driver: .init(availableLimits: { nil }, currentLimit: { nil }, setLimit: { _ in false }),
                ownershipPath: "/nonexistent/system-limit-original.json"))
        var off = BGConfig(); off.enabled = false
        func step() -> ControllerDecision {
            controller.step(config: off, battery: ControllerRig.battery(50), dryRun: false,
                desktop: .init(externalDisplayConnected: false, lidClosed: false, allowsAdapterDisconnect: true))
        }
        let blind = step()
        #expect(!released(blind))
        #expect(blind.chargingEnabled && blind.adapterConnected)
        #expect(fake.registers["CHTE"] == [1, 0, 0, 0])
        fake.reachable = true
        #expect(released(step()))
        #expect(fake.registers["CHTE"] == [0, 0, 0, 0])
    }

    // MARK: - Bestätigung in der App

    @Test func onlyANewerReleasedStatusConfirms() {
        var status = BGStatus()
        status.state = .disabled
        status.updatedAt = now.addingTimeInterval(20)
        // Zustand und Zeitpunkt allein beweisen nichts.
        #expect(BGNormalOperation.progress(status, requestedAt: now) == .waiting)
        status.releasedAll = false
        #expect(BGNormalOperation.progress(status, requestedAt: now) == .waiting)
        status.releasedAll = true
        #expect(BGNormalOperation.progress(status, requestedAt: now) == .confirmed)
        // Direktmodus und unbekannter Ladestand melden „nicht unterstützt“.
        status.state = .unsupported
        #expect(BGNormalOperation.progress(status, requestedAt: now) == .confirmed)
        for date in [now, now.addingTimeInterval(-20)] {
            status.updatedAt = date
            #expect(BGNormalOperation.progress(status, requestedAt: now) == .waiting)
        }
        status.updatedAt = now.addingTimeInterval(20)
        status.releasedAll = false
        for message in [ControllerLogic.restoreFailedMessage, BGNormalOperation.controlFailedMessage] {
            status.message = "Batterieschutz deaktiviert · " + message
            #expect(BGNormalOperation.progress(status, requestedAt: now) == .failed(message))
        }
        status.message = nil
        status.releasedAll = true
        status.managedPolicy = BGManagedPolicy(protectionEnabled: true)
        guard case .failed = BGNormalOperation.progress(status, requestedAt: now) else {
            Issue.record("Eine IT-Vorgabe „Schutz an“ darf nie als Erfolg gelten.")
            return
        }
    }

    private func newStatus(released: Bool) -> BGStatus {
        var status = BGStatus()
        status.releasedAll = released
        status.updatedAt = Date().addingTimeInterval(10)
        return status
    }

    /// Ein Dienst, der nichts bestätigt.
    private func unconfirmed(policy: BGManagedPolicy? = nil, switchedOff: Bool = false,
                             files: Set<String> = []) async -> String? {
        await ServiceManager.confirmNormalOperation(switchedOff: switchedOff, apply: { nil },
            status: { var status = BGStatus(); status.managedPolicy = policy; return status },
            fileExists: { files.contains($0) }, timeout: .milliseconds(20), interval: .milliseconds(1))
    }

    @Test func confirmationWaitsForReleasedAll() async {
        var reads = 0
        let confirmed = await ServiceManager.confirmNormalOperation(apply: { nil }, status: {
            reads += 1
            return newStatus(released: reads >= 3)
        }, timeout: .seconds(5), interval: .milliseconds(1))
        #expect(confirmed == nil)
        #expect(reads == 3)

        let rejected = await ServiceManager.confirmNormalOperation(apply: { "gesperrt" },
            status: { newStatus(released: true) }, fileExists: { _ in false })
        #expect(rejected?.hasPrefix("gesperrt\n") == true)
    }

    @Test func refusalsNameWhatIsOpenAndTheNextStep() async {
        let plain = await unconfirmed()
        #expect(plain == "Der Dienst hat den Normalbetrieb nicht bestätigt.\nStarte den Mac neu und versuche es dann erneut.")

        let open = await unconfirmed(files: [BGOpenRecord.systemLimit.path, BGOpenRecord.powerMode.path])
        #expect(open?.contains("Noch offen: macOS-Ladelimit, Energiemodus.") == true)

        for policy in [BGManagedPolicy(lockSettings: true), BGManagedPolicy(protectionEnabled: true)] {
            let managed = await unconfirmed(policy: policy)
            #expect(managed?.hasSuffix("Deine IT muss die Vorgabe im Konfigurationsprofil aufheben.") == true)
        }
        let off = await unconfirmed(switchedOff: true)
        #expect(off?.contains("Anmeldeobjekte") == true)

        let outdated = await ServiceManager.confirmNormalOperation(daemonOutdated: true, apply: {
            Issue.record("Ein alter Dienst kann nichts bestätigen.")
            return nil
        }, status: { BGStatus() }, fileExists: { $0 == BGOpenRecord.sleepDisabled.path })
        #expect(outdated == "Der Hintergrunddienst ist veraltet.\nNoch offen: Schlafsperre.\nStarte den Mac neu und versuche es dann erneut.")
    }

    @Test func theButtonIsBusyUntilTheDaemonAnswered() async {
        let services = ServiceManager()
        await services.performNormalOperation {
            #expect(services.normalOperation == .running)
            return nil
        }
        #expect(services.normalOperation == .confirmed)
        await services.performNormalOperation { "kaputt" }
        #expect(services.normalOperation == .failed("kaputt"))
        services.normalOperation = .running
        await services.performNormalOperation {
            Issue.record("Solange eine Aktion läuft, startet keine zweite.")
            return nil
        }
        #expect(services.normalOperation == .running)
    }

    // MARK: - Dienst entfernen

    private func remove(enabled: Bool, failure: String? = nil, files: Set<String> = [])
        async -> (refusal: String?, restores: Int, unregisters: Int) {
        var restores = 0, unregisters = 0
        let refusal = await ServiceManager.removeService(daemonEnabled: enabled,
            restore: { restores += 1; return failure },
            fileExists: { files.contains($0) }, unregister: { unregisters += 1 })
        return (refusal, restores, unregisters)
    }

    @Test func anEnabledServiceIsOnlyRemovedAfterAConfirmedRestore() async {
        let failed = await remove(enabled: true, failure: "Wiederherstellung fehlgeschlagen")
        #expect(failed.refusal == "Wiederherstellung fehlgeschlagen")
        #expect(failed.restores == 1 && failed.unregisters == 0)

        let left = await remove(enabled: true, files: [BGOpenRecord.powerMode.path])
        #expect(left.refusal?.contains("Noch offen: Energiemodus.") == true)
        #expect(left.unregisters == 0)

        let clean = await remove(enabled: true)
        #expect(clean.refusal == nil && clean.restores == 1 && clean.unregisters == 1)
    }

    @Test func aSwitchedOffServiceIsOnlyRemovedWithoutOpenRecords() async {
        for record in BGOpenRecord.allCases {
            let open = await remove(enabled: false, files: [record.path])
            #expect(open.refusal?.contains("Anmeldeobjekte") == true, "\(record)")
            #expect(open.refusal?.contains(record.title) == true, "\(record)")
            #expect(open.restores == 0 && open.unregisters == 0, "\(record)")
        }
        let clean = await remove(enabled: false)
        #expect(clean.refusal == nil && clean.restores == 0 && clean.unregisters == 1)
    }

    /// Ein Skript-Dienst darf nicht an der Merkdatei-Prüfung des gebündelten Wegs hängen bleiben.
    @Test func aScriptDaemonIsRemovedByTheScript() {
        #expect(ServiceManager.removesViaScript(bundled: nil, legacyInstalled: false))
        #expect(ServiceManager.removesViaScript(bundled: .notRegistered, legacyInstalled: false))
        for status in [SMAppService.Status.notFound, .requiresApproval] {
            #expect(ServiceManager.removesViaScript(bundled: status, legacyInstalled: true), "\(status.rawValue)")
            #expect(!ServiceManager.removesViaScript(bundled: status, legacyInstalled: false), "\(status.rawValue)")
        }
        #expect(!ServiceManager.removesViaScript(bundled: .enabled, legacyInstalled: true))
    }

    @Test func everyRegisteredServiceCanBeRemoved() {
        for status in [SMAppService.Status.enabled, .requiresApproval] {
            #expect(ServiceManager.isRegistered(bundled: status, legacyInstalled: false), "\(status.rawValue)")
        }
        for status in [SMAppService.Status.notRegistered, .notFound, nil] {
            #expect(!ServiceManager.isRegistered(bundled: status, legacyInstalled: false))
            #expect(ServiceManager.isRegistered(bundled: status, legacyInstalled: true))
        }
    }

    // MARK: - Andere Ladeprogramme

    @Test func conflictingToolsAreNamed() {
        func detect(_ running: Set<String> = [], files: Set<String> = []) -> [String] {
            BGConflictingTools.detect(runningBundleIDs: running, fileExists: { files.contains($0) })
        }
        #expect(detect() == [])
        #expect(detect(["com.apple.finder"]) == [])
        for id in ["com.apphousekitchen.aldente-pro", "com.apphousekitchen.aldente-pro-setapp",
                   "com.davidwernhart.AlDente"] {
            #expect(detect([id]) == ["AlDente"], "\(id)")
        }
        #expect(detect(["software.micropixels.BatFi"]) == ["BatFi"])
        #expect(detect(["cc.chlc.batt"]) == ["batt"])
        for path in ["/Library/LaunchDaemons/com.apphousekitchen.aldente-pro.helper.plist",
                     "/Library/LaunchDaemons/com.davidwernhart.Helper.plist"] {
            #expect(detect(files: [path]) == ["AlDente"], "\(path)")
        }
        for path in ["/Library/LaunchDaemons/cc.chlc.batt.plist",
                     "/Library/LaunchDaemons/homebrew.mxcl.batt.plist",
                     "/Library/LaunchDaemons/sh.brew.batt.plist"] {
            #expect(detect(files: [path]) == ["batt"], "\(path)")
        }
        #expect(detect(["cc.chlc.batt", "software.micropixels.BatFi", "com.apphousekitchen.aldente-pro"],
                       files: ["/Library/LaunchDaemons/cc.chlc.batt.plist"]) == ["AlDente", "BatFi", "batt"])
    }
}
