import Testing
import Foundation
import BatteryGuardShared
@testable import batteryguardd

struct SystemChargeLimitTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let limits = [80, 85, 90, 95, 100]

    func evaluate(_ config: BGConfig, percent: Int = 70, plugged: Bool = true, temperature: Double = 25,
                  previous: ControllerDecision? = nil, available: [Int]? = nil) -> ControllerDecision {
        var battery = BatteryInfo()
        battery.percent = percent
        battery.pluggedIn = plugged
        battery.temperatureCelsius = temperature
        return ControllerLogic.evaluate(config: config.sanitized(), battery: battery, previousDecision: previous,
            hasChargeControl: false, hasDischargeControl: true, systemChargeLimits: available ?? limits, now: now)
    }

    func systemConfig(upper: Int = 80) -> BGConfig {
        var config = BGConfig()
        config.mode = .systemLimit
        config.lowerLimit = upper - 5
        config.upperLimit = upper
        return config
    }

    @Test func targetRoundsUpToTheNextOfferedStep() {
        #expect(BGSystemChargeLimit.target(for: 60, available: limits) == 80)
        #expect(BGSystemChargeLimit.target(for: 82, available: limits) == 85)
        #expect(BGSystemChargeLimit.target(for: 100, available: limits) == 100)
        #expect(BGSystemChargeLimit.target(for: 90, available: [100, 80, 0, 101]) == 100)
        #expect(BGSystemChargeLimit.target(for: 80, available: []) == nil)
    }

    @Test func limitFollowsProfileWithoutTouchingSMC() {
        let charging = evaluate(systemConfig(upper: 60), percent: 70)
        #expect(charging.systemChargeLimit == 80 && charging.state == .charging)
        #expect(charging.chargingEnabled && charging.adapterConnected)
        let holding = evaluate(systemConfig(upper: 90), percent: 90)
        #expect(holding.systemChargeLimit == 90 && holding.state == .holding)
        #expect(evaluate(systemConfig(), percent: 50, plugged: false).state == .onBattery)
        #expect(evaluate(systemConfig(), percent: 50, plugged: false).systemChargeLimit == 80)
    }

    @Test func disabledPausedAndFullChargeRelease() {
        var config = systemConfig()
        config.enabled = false
        let disabled = evaluate(config)
        #expect(disabled.systemChargeLimit == nil && disabled.releasesSystemLimit)
        config = systemConfig()
        config.pauseUntil = now.addingTimeInterval(600)
        #expect(evaluate(config).systemChargeLimit == 100)
        config = systemConfig()
        config.chargeToFullOnce = true
        #expect(evaluate(config).systemChargeLimit == 100)
        #expect(evaluate(config, percent: 100).resetChargeToFullOnce)
    }

    @Test func heatProtectionLowersToTheMinimumStepWithRecovery() {
        var config = systemConfig(upper: 95)
        config.heatProtectionCelsius = 40
        let hot = evaluate(config, percent: 85, temperature: 42)
        #expect(hot.systemChargeLimit == 80 && hot.heatProtectionActive)
        #expect(evaluate(config, percent: 85, temperature: 39, previous: hot).systemChargeLimit == 80)
        #expect(evaluate(config, percent: 85, temperature: 37, previous: hot).systemChargeLimit == 95)
    }

    @Test func topUpUsesFullLimitAndOtherPlansComplete() {
        var config = systemConfig()
        config.specialChargePlan = BGSpecialChargePlan(kind: .topUp, targetPercent: 100,
            createdAt: now, expiresAt: now.addingTimeInterval(3600))
        let topUp = evaluate(config, percent: 85)
        #expect(topUp.systemChargeLimit == 100 && topUp.completedSpecialRequestID == nil)

        config.specialChargePlan = BGSpecialChargePlan(kind: .discharge, targetPercent: 60,
            createdAt: now, expiresAt: now.addingTimeInterval(3600))
        let discharge = evaluate(config)
        #expect(discharge.systemChargeLimit == nil)
        #expect(discharge.completedSpecialRequestID == config.specialChargePlan?.requestID)
        #expect(discharge.adapterConnected)
    }

    @Test func unavailableSystemLimitIsUnsupported() {
        let decision = evaluate(systemConfig(), available: [])
        #expect(decision.state == .unsupported && decision.systemChargeLimit == nil)
    }

    @Test func controllerWritesOnlyOfferedChangedValuesAndVerifies() {
        final class Recorder: @unchecked Sendable {
            var current = 80
            var writes: [Int] = []
            var accept = true
        }
        let recorder = Recorder()
        // Nie die echte Besitzdatei unter /Library lesen oder anlegen.
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("bg-limit-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let controller = SystemChargeLimitController(driver: .init(
            availableLimits: { [80, 85, 90, 95, 100] },
            currentLimit: { recorder.current },
            setLimit: { value in
                recorder.writes.append(value)
                if recorder.accept { recorder.current = value }
                return true
            }), ownershipPath: path)
        #expect(controller.apply(80, dryRun: false, logger: nil))
        #expect(recorder.writes.isEmpty)
        #expect(controller.apply(90, dryRun: false, logger: nil))
        #expect(recorder.writes == [90])
        #expect(!controller.apply(70, dryRun: false, logger: nil))
        #expect(controller.apply(95, dryRun: true, logger: nil))
        #expect(recorder.writes == [90])
        recorder.accept = false
        #expect(!controller.apply(100, dryRun: false, logger: nil))
    }

    @Test func disabledProtectionReturnsTheUsersOwnLimit() {
        let rig = ControllerRig(chargeControl: false)
        rig.limit.current = 85
        var config = systemConfig()
        rig.step(config, ControllerRig.battery(70))
        #expect(rig.limit.current == 80)
        config.enabled = false
        rig.step(config, ControllerRig.battery(70))
        #expect(rig.limit.current == 85)
        #expect(rig.limit.writes == [80, 85])
    }

    @Test func protectionNeverEnabledLeavesTheLimitAlone() {
        let rig = ControllerRig(chargeControl: false)
        rig.limit.current = 85
        var config = systemConfig()
        config.enabled = false
        rig.step(config, ControllerRig.battery(70))
        #expect(rig.limit.current == 85 && rig.limit.writes.isEmpty)
    }

    @Test func disabledProtectionWritesNoLimitBeforeSleep() {
        let rig = ControllerRig(chargeControl: false)
        rig.limit.current = 85
        var config = systemConfig()
        config.enabled = false
        config.stopChargingWhenSleeping = true
        rig.sleep(config, ControllerRig.battery(70))
        #expect(rig.limit.current == 85 && rig.limit.writes.isEmpty)
    }

    @Test func disabledProtectionReleasesDespiteASpecialPlanOrMissingSteps() {
        var config = systemConfig()
        config.enabled = false
        config.specialChargePlan = BGSpecialChargePlan(kind: .topUp, targetPercent: 100,
            createdAt: now, expiresAt: now.addingTimeInterval(3600))
        for available in [limits, []] {
            let decision = evaluate(config, available: available)
            #expect(decision.state == .disabled && decision.systemChargeLimit == nil && decision.releasesSystemLimit)
            #expect(decision.completedSpecialRequestID == config.specialChargePlan?.requestID)
        }
        // Auch eine offene Volllade-Anforderung hält die Freigabe nicht auf; sie wird gelöscht.
        config.specialChargePlan = nil
        config.chargeToFullOnce = true
        let full = evaluate(config)
        #expect(full.systemChargeLimit == nil && full.releasesSystemLimit && full.resetChargeToFullOnce)
    }

    @Test func switchingProtectionOffDuringAFullChargeReturnsTheUsersLimit() throws {
        let rig = ControllerRig(chargeControl: false)
        rig.limit.current = 85
        var config = try BGChargingActionRequest(action: .fullCharge).applying(to: systemConfig())
        rig.step(config, ControllerRig.battery(70))
        #expect(rig.limit.current == 100)
        config = try BGChargingActionRequest(action: .protection, enabled: false).applying(to: config)
        let released = rig.step(config, ControllerRig.battery(70))
        #expect(rig.limit.current == 85)
        #expect(released.resetChargeToFullOnce)
        // Wie `main.swift`: Die Anforderung verschwindet und läuft beim Wiedereinschalten nicht weiter.
        config = BGChargeCompletion.applying(snapshot: config, to: config, at: Date())
        #expect(!config.chargeToFullOnce && config.fullChargeUntil == nil && config.fullChargeRequestID == nil)
        config = try BGChargingActionRequest(action: .protection, enabled: true).applying(to: config)
        rig.step(config, ControllerRig.battery(70))
        #expect(rig.limit.current == 80)
    }

    @Test func releaseStaysMarkedWhenTheSwitchesFail() {
        let rig = ControllerRig(chargeControl: false)
        var config = systemConfig()
        config.enabled = false
        rig.hardware.writesSucceed = false
        let decision = rig.step(config, ControllerRig.battery(70))
        #expect(decision.state == .unsupported && decision.releasesSystemLimit)
    }

    @Test func failedRestoreIsShownAndRetried() {
        let failure = "Eigenes macOS-Ladelimit konnte nicht wiederhergestellt werden"
        let rig = ControllerRig(chargeControl: false)
        rig.limit.current = 85
        var config = systemConfig()
        rig.step(config, ControllerRig.battery(70))
        config.enabled = false
        rig.limit.accepts = false
        #expect(rig.step(config, ControllerRig.battery(70)).message?.contains(failure) == true)
        #expect(rig.limit.current == 80)
        rig.limit.accepts = true
        #expect(rig.step(config, ControllerRig.battery(70)).message == "Batterieschutz deaktiviert")
        #expect(rig.limit.current == 85)
        // Dasselbe beim Verlassen des Modus.
        config.enabled = true
        rig.step(config, ControllerRig.battery(70))
        config.mode = .native
        rig.limit.accepts = false
        #expect(rig.step(config, ControllerRig.battery(70)).message?.contains(failure) == true)
    }

    @Test func noLimitIsSetWhenTheOriginalCannotBeRecorded() {
        final class Recorder: @unchecked Sendable { var writes: [Int] = [] }
        let recorder = Recorder()
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("bg-limit-\(UUID().uuidString)/original.json").path
        let controller = SystemChargeLimitController(driver: .init(
            availableLimits: { [80, 85, 90, 95, 100] }, currentLimit: { 85 },
            setLimit: { recorder.writes.append($0); return true },
            setLimitDirect: { recorder.writes.append($0); return true }), ownershipPath: path)
        #expect(!controller.apply(80, dryRun: false, logger: nil))
        #expect(!controller.apply(60, allowDirect: true, dryRun: false, logger: nil))
        #expect(recorder.writes.isEmpty)
    }

    /// Ohne gesetztes Limit meldet macOS keinen Wert; das entspricht 100 %.
    @Test func unreadableCurrentLimitIsRecordedAsHundred() {
        final class Fake: @unchecked Sendable { var current: Int?; var writes: [Int] = [] }
        let fake = Fake()
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("bg-limit-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let controller = SystemChargeLimitController(driver: .init(
            availableLimits: { [80, 85, 90, 95, 100] }, currentLimit: { fake.current },
            setLimit: { fake.writes.append($0); fake.current = $0 == 100 ? nil : $0; return true }), ownershipPath: path)
        #expect(controller.apply(80, dryRun: false, logger: nil))
        #expect(FileManager.default.contents(atPath: path) == Data("100".utf8))
        #expect(controller.restoreOriginal(dryRun: false, logger: nil))
        #expect(fake.writes == [80, 100])
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    /// Legt eine Steuerung mit eigener Besitzdatei an und räumt sie danach weg.
    private func withController(current: @escaping () -> Int?, setLimit: @escaping (Int) -> Bool,
                                _ body: (SystemChargeLimitController, String) -> Void) {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("bg-limit-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        body(SystemChargeLimitController(driver: .init(availableLimits: { [80, 85, 90, 95, 100] },
            currentLimit: current, setLimit: setLimit, setLimitDirect: { _ in false }), ownershipPath: path), path)
    }

    /// Sonst bliebe eine Merkdatei für ein nie geändertes Limit liegen und sperrte die Deinstallation.
    @Test(arguments: [nil, 85] as [Int?])
    func aRejectedFirstChangeLeavesNoRecord(current: Int?) {
        withController(current: { current }, setLimit: { _ in false }) { controller, path in
            #expect(!controller.apply(80, dryRun: false, logger: nil))
            #expect(!FileManager.default.fileExists(atPath: path))
        }
    }

    @Test func theRecordStaysWhenTheLimitMayHaveChanged() {
        // Angenommen, aber anders zurückgelesen.
        withController(current: { 85 }, setLimit: { _ in true }) { controller, path in
            #expect(!controller.apply(80, dryRun: false, logger: nil))
            #expect(FileManager.default.fileExists(atPath: path))
        }
        // Der direkt geschriebene Wert kann noch wirken.
        withController(current: { 85 }, setLimit: { _ in false }) { controller, path in
            #expect(!controller.apply(60, allowDirect: true, dryRun: false, logger: nil))
            #expect(FileManager.default.fileExists(atPath: path))
        }
        // Eine ältere Merkdatei gehört zu einer früheren Änderung und bleibt.
        withController(current: { 80 }, setLimit: { _ in false }) { controller, path in
            #expect(FileManager.default.createFile(atPath: path, contents: Data("85".utf8)))
            #expect(!controller.apply(90, dryRun: false, logger: nil))
            #expect(FileManager.default.contents(atPath: path) == Data("85".utf8))
        }
    }

    @Test(arguments: [nil, 80] as [Int?])
    func settingHundredSucceedsWhenMacOSThenReportsNoLimit(start: Int?) {
        var current = start
        withController(current: { current }, setLimit: { current = $0 == 100 ? nil : $0; return true }) { controller, _ in
            #expect(controller.apply(100, dryRun: false, logger: nil))
        }
        // Bei jedem anderen Wert bleibt ein fehlender Messwert ein Fehlschlag.
        withController(current: { nil }, setLimit: { _ in true }) { controller, _ in
            #expect(!controller.apply(90, dryRun: false, logger: nil))
        }
    }

    @Test func unknownModeFromNewerAppIsReadAsObservingAndPathIsReported() throws {
        let decoded = try BGJSON.decoder().decode(BGConfig.self, from: Data(#"{"mode":"systemLimit"}"#.utf8))
        #expect(decoded.mode == .systemLimit)
        #expect(BGControlPath(smcKeys: ["CHIE"], mode: .systemLimit, systemLimitAvailable: true) == .systemLimit)
        #expect(BGControlPath(smcKeys: ["CHIE"], mode: .systemLimit, systemLimitAvailable: false) == BGControlPath.none)
    }
}
