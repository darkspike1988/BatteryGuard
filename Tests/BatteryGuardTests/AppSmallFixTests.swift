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

    @Test func unverifiedActionsAreOfferedOnlyForExistingTasks() {
        #expect(ScheduledTasksView.selectableKinds(editing: nil) == [.profile, .limit, .pause, .topUp])
        #expect(ScheduledTasksView.selectableKinds(editing: .limit) == [.profile, .limit, .pause, .topUp])
        #expect(ScheduledTasksView.selectableKinds(editing: .hold) == [.profile, .limit, .pause, .topUp, .hold])
        #expect(ScheduledTasksView.selectableKinds(editing: .discharge) == [.profile, .limit, .pause, .topUp, .discharge])
    }
}
