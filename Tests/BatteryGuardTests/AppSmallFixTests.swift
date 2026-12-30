import Foundation
import Testing
import BatteryGuardShared
@testable import BatteryGuard

@MainActor
struct AppSmallFixTests {
    /// `loadConfig` kehrt ohne Datei früh zurück, darum liegt immer eine gültige vor.
    private func fixture() throws -> (ConfigStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("config.json")
        try BGJSON.encoder().encode(BGConfig()).write(to: url)
        return (ConfigStore(configURL: url), directory)
    }

    private var pastTravel: BGChargingActionRequest {
        BGChargingActionRequest(action: .travel, readyAt: Date(timeIntervalSince1970: 0))
    }

    @Test func actionErrorSurvivesAStatusReload() throws {
        let (store, directory) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(!store.performAction(pastTravel))
        let message = store.writeErrorMessage
        store.loadConfig()
        #expect(store.hasWriteError && store.writeErrorMessage == message)
        store.loadConfig(now: Date() + 31)
        #expect(!store.hasWriteError && store.writeErrorMessage == nil)
    }

    @Test func invalidPauseDurationSurvivesAStatusReload() throws {
        let (store, directory) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        store.pause(for: 30)
        let message = store.writeErrorMessage
        store.loadConfig()
        #expect(store.hasWriteError && store.writeErrorMessage == message)
        store.loadConfig(now: Date() + 31)
        #expect(!store.hasWriteError && store.writeErrorMessage == nil)
    }

    @Test func nextSuccessfulActionOrSaveClearsTheActionError() throws {
        let (store, directory) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(!store.performAction(pastTravel))
        #expect(store.performAction(BGChargingActionRequest(action: .profile, profile: "desk")))
        store.loadConfig()
        #expect(!store.hasWriteError)

        #expect(!store.performAction(pastTravel))
        store.config.upperLimit = 90
        store.flushPendingSave()
        store.loadConfig()
        #expect(!store.hasWriteError)
    }

    @Test func staleSampleIsReadAgainOnEveryBackgroundRefresh() {
        var reads = 0
        let store = StatusStore(startImmediately: false, reader: {
            reads += 1
            return BGPowerFlowSample(sampledAt: Date().addingTimeInterval(-60), inputWatts: 30)
        })
        let initial = reads
        store.refreshStatus()
        store.refreshStatus()
        #expect(reads == initial + 2)
    }

    @Test func freshSampleIsNotReadAgainInTheBackground() {
        var reads = 0
        let store = StatusStore(startImmediately: false, reader: {
            reads += 1
            return BGPowerFlowSample(inputWatts: 30)
        })
        let initial = reads
        store.refreshStatus()
        store.refreshStatus()
        #expect(reads == initial)
    }

    @Test func missingExternalPowerIsNotifiedOnlyAfterTwoSamples() {
        var policy = AnomalyNotificationPolicy()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func check(_ anomalies: [BGChargeAnomaly], at offset: TimeInterval) -> [BGChargeAnomaly] {
            policy.anomaliesToNotify(anomalies, sampledAt: start.addingTimeInterval(offset))
        }
        #expect(check([.externalPowerMissing], at: 0).isEmpty)
        // Derselbe Messwert, erneut ausgewertet, zählt nicht doppelt.
        #expect(check([.externalPowerMissing], at: 0).isEmpty)
        #expect(check([.externalPowerMissing], at: 60) == [.externalPowerMissing])
        #expect(check([.externalPowerMissing], at: 120).isEmpty)
        // Ein Messwert ohne die Auffälligkeit setzt die Zählung zurück.
        #expect(check([], at: 180).isEmpty)
        #expect(check([.externalPowerMissing], at: 240).isEmpty)
        #expect(check([], at: 300).isEmpty)
        #expect(check([.externalPowerMissing], at: 360).isEmpty)
        #expect(check([.externalPowerMissing], at: 420) == [.externalPowerMissing])
    }

    @Test func otherAnomaliesAreNotifiedImmediatelyAndOnlyOnce() {
        var policy = AnomalyNotificationPolicy()
        #expect(policy.anomaliesToNotify([.appleCalibration], sampledAt: nil) == [.appleCalibration])
        #expect(policy.anomaliesToNotify([.appleCalibration], sampledAt: nil).isEmpty)
        #expect(policy.anomaliesToNotify([], sampledAt: nil).isEmpty)
        #expect(policy.anomaliesToNotify([.overLimit(percent: 90, limit: 80)], sampledAt: nil)
                == [.overLimit(percent: 90, limit: 80)])
        // Ein steigender Ladestand ist dieselbe Auffälligkeit.
        #expect(policy.anomaliesToNotify([.overLimit(percent: 91, limit: 80)], sampledAt: nil).isEmpty)
    }

    @Test func unverifiedActionsAreOfferedOnlyForExistingTasks() {
        #expect(ScheduledTasksView.selectableKinds(editing: nil) == [.profile, .limit, .pause, .topUp])
        #expect(ScheduledTasksView.selectableKinds(editing: .limit) == [.profile, .limit, .pause, .topUp])
        #expect(ScheduledTasksView.selectableKinds(editing: .hold) == [.profile, .limit, .pause, .topUp, .hold])
        #expect(ScheduledTasksView.selectableKinds(editing: .discharge) == [.profile, .limit, .pause, .topUp, .discharge])
    }
}
