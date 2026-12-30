import Foundation
import Testing
import BatteryGuardShared
@testable import BatteryGuard
@testable import batteryguardd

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

    // MARK: - Bestätigung durch den Dienst

    @Test func normalOperationNeedsAFreshAndCleanStatus() {
        var status = BGStatus()
        status.state = .disabled
        // Ein gerade laufender Durchlauf kann noch den alten Stand gelesen haben.
        status.updatedAt = now.addingTimeInterval(1)
        #expect(BGNormalOperation.progress(status, requestedAt: now) == .waiting)
        status.updatedAt = now.addingTimeInterval(20)
        #expect(BGNormalOperation.progress(status, requestedAt: now) == .confirmed)
        status.state = .onBattery
        #expect(BGNormalOperation.progress(status, requestedAt: now) == .confirmed)
        for state in [BGChargeState.charging, .holding, .discharging, .unsupported] {
            status.state = state
            #expect(BGNormalOperation.progress(status, requestedAt: now) == .waiting, "\(state)")
        }
        status.state = .disabled
        status.message = "Batterieschutz deaktiviert · " + ControllerLogic.restoreFailedMessage
        #expect(BGNormalOperation.progress(status, requestedAt: now)
                == .failed(ControllerLogic.restoreFailedMessage))
        status.message = nil
        status.managedPolicy = BGManagedPolicy(protectionEnabled: true)
        guard case .failed = BGNormalOperation.progress(status, requestedAt: now) else {
            Issue.record("Eine IT-Vorgabe „Schutz an“ darf nie als Erfolg gelten.")
            return
        }
    }

    @Test func removalWaitsForTheServiceToConfirm() async {
        var reads = 0
        let confirmed = await ServiceManager.confirmNormalOperation(apply: { nil }, status: {
            reads += 1
            var status = BGStatus()
            status.state = reads < 3 ? .holding : .disabled
            status.updatedAt = Date().addingTimeInterval(10)
            return status
        }, timeout: .seconds(5), interval: .milliseconds(1))
        #expect(confirmed == nil)
        #expect(reads == 3)

        let rejected = await ServiceManager.confirmNormalOperation(apply: { "gesperrt" }, status: {
            Issue.record("Ohne gespeicherte Änderung wird nicht gewartet.")
            return BGStatus()
        })
        #expect(rejected == "gesperrt")

        let silent = await ServiceManager.confirmNormalOperation(apply: { nil }, status: { BGStatus() },
            timeout: .milliseconds(20), interval: .milliseconds(1))
        #expect(silent != nil)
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
