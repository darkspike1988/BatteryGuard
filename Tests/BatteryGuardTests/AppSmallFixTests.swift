import Foundation
import Testing
import BatteryGuardShared
@testable import BatteryGuard

@MainActor
struct AppSmallFixTests {
    @Test func unverifiedActionsAreOfferedOnlyForExistingTasks() {
        #expect(ScheduledTasksView.selectableKinds(editing: nil) == [.profile, .limit, .pause, .topUp])
        #expect(ScheduledTasksView.selectableKinds(editing: .limit) == [.profile, .limit, .pause, .topUp])
        #expect(ScheduledTasksView.selectableKinds(editing: .hold) == [.profile, .limit, .pause, .topUp, .hold])
        #expect(ScheduledTasksView.selectableKinds(editing: .discharge) == [.profile, .limit, .pause, .topUp, .discharge])
    }
}
