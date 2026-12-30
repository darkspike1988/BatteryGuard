import Testing
import Foundation
@testable import batteryguardd

/// Wächter gegen eine hängende Regelschleife, ohne echte Hardware und ohne den Prozess zu beenden.
struct TickWatchdogTests {
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var isSet = false
        var value: Bool { lock.withLock { isSet } }
        func set() { lock.withLock { isSet = true } }
    }

    /// Vom hängenden Dienst hinterlassene Schlafsperre samt Marker-Datei.
    private final class SleepLock {
        var marker = true
        var disabled = true
        var writable = true
        var onReset: () -> Void = {}
        var guardian: ClamshellSleepGuard {
            ClamshellSleepGuard(driver: .init(setSleepDisabled: {
                self.onReset()
                guard self.writable else { return false }
                self.disabled = $0
                return true
            }, sleepNow: {}, markerExists: { self.marker }, setMarker: { self.marker = $0 }))
        }
    }

    private func blockedHardware() -> FakeChargeHardware {
        let hardware = FakeChargeHardware()
        hardware.chargingEnabled = false
        hardware.adapterConnected = false
        return hardware
    }

    /// Erst SMC, dann Schlafsperre, dann Protokoll: Ein blockiertes Log-Volume darf nichts aufhalten.
    @Test func stallRestoreWritesSwitchesThenLiftsTheSleepLockThenLogs() {
        let hardware = blockedHardware()
        let sleep = SleepLock()
        var switchesDoneAtSleepReset: [Bool] = []
        sleep.onReset = { switchesDoneAtSleepReset.append(hardware.chargingEnabled && hardware.adapterConnected) }
        var allDoneAtReport: [Bool] = []
        StallRecovery.restoreHardware(dryRun: false, hardware: { hardware }, sleepGuard: sleep.guardian, report: { _ in
            allDoneAtReport.append(hardware.chargingEnabled && hardware.adapterConnected && !sleep.disabled)
        })
        #expect(switchesDoneAtSleepReset == [true])
        #expect(!sleep.disabled && !sleep.marker)
        #expect(!allDoneAtReport.isEmpty && allDoneAtReport.allSatisfy { $0 })
    }

    @Test func stallRestoreLiftsTheSleepLockWithoutSMC() {
        let sleep = SleepLock()
        var messages: [String] = []
        StallRecovery.restoreHardware(dryRun: false, hardware: { nil }, sleepGuard: sleep.guardian,
                                      report: { messages.append($0) })
        #expect(!sleep.disabled && !sleep.marker)
        #expect(messages.contains { $0.contains("AppleSMC") })
    }

    @Test func stallRestoreKeepsTheMarkerWhenTheSleepLockStays() {
        let sleep = SleepLock()
        sleep.writable = false
        var messages: [String] = []
        StallRecovery.restoreHardware(dryRun: false, hardware: { FakeChargeHardware() }, sleepGuard: sleep.guardian,
                                      report: { messages.append($0) })
        #expect(sleep.marker && sleep.disabled)
        #expect(messages.contains { $0.contains("Schlafsperre konnte nicht") })
    }

    @Test func stallRestoreChangesNothingInDryRun() {
        let sleep = SleepLock()
        var hardwareRequested = false
        var messages: [String] = []
        StallRecovery.restoreHardware(dryRun: true, hardware: { hardwareRequested = true; return nil },
                                      sleepGuard: sleep.guardian, report: { messages.append($0) })
        #expect(!hardwareRequested)
        #expect(sleep.marker && sleep.disabled)
        #expect(messages.count == 1)
    }

    @Test func freshWatchdogIsNotStalled() {
        let watchdog = TickWatchdog(now: 1000)
        #expect(!watchdog.isStalled(now: 1000))
    }

    @Test func stalledOnlyAfterTheLimit() {
        #expect(TickWatchdog.limit == 300)
        let watchdog = TickWatchdog(now: 1000)
        #expect(!watchdog.isStalled(now: 1000 + TickWatchdog.limit))
        #expect(watchdog.isStalled(now: 1000 + TickWatchdog.limit + 1))
    }

    @Test func aBeatResetsTheTimer() {
        let watchdog = TickWatchdog(limit: 10, now: 0)
        #expect(watchdog.isStalled(now: 11))
        watchdog.beat(now: 11)
        #expect(!watchdog.isStalled(now: 21))
        #expect(watchdog.isStalled(now: 22))
    }

    /// Hängt auch die Wiederherstellung, endet der Dienst nach der Frist trotzdem.
    @Test func recoveryExitsEvenIfRestoreHangs() {
        let start = ProcessInfo.processInfo.systemUptime
        var codes: [Int32] = []
        StallRecovery.run(restore: { Thread.sleep(forTimeInterval: 5) }, deadline: 0.2, exit: { codes.append($0) })
        #expect(codes == [70])
        #expect(ProcessInfo.processInfo.systemUptime - start < 2)
    }

    @Test func recoveryRestoresBeforeExiting() {
        let restored = Flag()
        var restoredAtExit: [Bool] = []
        StallRecovery.run(restore: {
            Thread.sleep(forTimeInterval: 0.1)
            restored.set()
        }, deadline: 5, exit: { _ in restoredAtExit.append(restored.value) })
        #expect(restoredAtExit == [true])
    }
}
