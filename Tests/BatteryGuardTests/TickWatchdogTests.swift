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
