import Testing
import Foundation
import BatteryGuardShared
@testable import batteryguardd

struct SoCPowerMonitorTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func plist(_ processor: [String: Any]) -> Data {
        var data = try! PropertyListSerialization.data(fromPropertyList: ["processor": processor, "is_delta": true],
                                                       format: .xml, options: 0)
        data.append(0) // powermetrics trennt Datensätze mit NUL
        return data
    }

    @Test func parsesMilliwattsAndSkipsInvalidValues() {
        let power = SoCPowerMonitor.parse(plist(["cpu_power": 543.2, "gpu_power": 21.8, "ane_power": 0.0]), sampledAt: now)
        #expect(power?.cpuWatts == 0.5432)
        #expect(power?.socWatts.map { abs($0 - 0.565) < 0.0001 } == true)
        #expect(SoCPowerMonitor.parse(plist(["cpu_power": -1, "gpu_power": "x"]), sampledAt: now) == nil)
        #expect(SoCPowerMonitor.parse(Data("garbage".utf8), sampledAt: now) == nil)
    }

    @Test func freshnessCoversTheSamplingInterval() {
        let power = BGSoCPower(sampledAt: now, cpuWatts: 1, gpuWatts: nil, aneWatts: nil)
        #expect(power.isFresh(at: now.addingTimeInterval(60)))
        #expect(!power.isFresh(at: now.addingTimeInterval(120)))
        #expect(BGSoCPower(sampledAt: now, cpuWatts: .nan, gpuWatts: 2000, aneWatts: nil).socWatts == nil)
    }

    // Die Messung läuft im Hintergrund; der Zähler braucht deshalb eine Sperre (Thread Sanitizer).
    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var calls: Int { lock.withLock { value } }
        func increment() { lock.withLock { value += 1 } }
    }

    private func countingMonitor(_ counter: Counter, succeeds: Bool = true) -> SoCPowerMonitor {
        let data = succeeds ? plist(["cpu_power": 1000.0]) : Data("garbage".utf8)
        return SoCPowerMonitor(measure: {
            counter.increment()
            return data
        })
    }

    /// Wartet, bis die Bedingung gilt, höchstens eine halbe Sekunde.
    private func wait(until done: () -> Bool) async throws {
        for _ in 0..<50 where !done() { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func noMeasurementWithoutDemand() async throws {
        let counter = Counter()
        let monitor = countingMonitor(counter)
        #expect(!monitor.refreshIfDue(now: now))
        try await Task.sleep(for: .milliseconds(50))
        #expect(counter.calls == 0)
    }

    @Test func measuresWhileDemandIsRecent() async throws {
        let counter = Counter()
        let monitor = countingMonitor(counter)
        monitor.noteDemand(now: now)
        #expect(monitor.refreshIfDue(now: now.addingTimeInterval(SoCPowerMonitor.demandWindow)))
        try await wait { counter.calls == 1 }
        #expect(counter.calls == 1)
    }

    @Test func stopsMeasuringWhenDemandExpires() async throws {
        let counter = Counter()
        let monitor = countingMonitor(counter)
        monitor.noteDemand(now: now)
        monitor.refreshIfDue(now: now)
        try await wait { monitor.latest != nil }
        #expect(!monitor.refreshIfDue(now: now.addingTimeInterval(91)))
        try await Task.sleep(for: .milliseconds(50))
        #expect(counter.calls == 1)
    }

    @Test func onlyTheFirstValueAfterAPauseIsReported() async throws {
        let counter = Counter(), reported = Counter()
        let monitor = countingMonitor(counter)
        let start = Date()
        monitor.noteDemand(now: start)
        monitor.refreshIfDue(now: start, onFreshValue: { reported.increment() })
        try await wait { reported.calls == 1 }
        #expect(reported.calls == 1)
        // Der Wert ist noch frisch: Der nächste Regeltakt veröffentlicht den neuen ohnehin.
        let started = monitor.refreshIfDue(now: start.addingTimeInterval(31), onFreshValue: { reported.increment() })
        #expect(started)
        try await wait { counter.calls == 2 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(reported.calls == 1)
    }

    @Test func failedMeasurementIsNotReported() async throws {
        let counter = Counter(), reported = Counter()
        let monitor = countingMonitor(counter, succeeds: false)
        monitor.noteDemand(now: now)
        monitor.refreshIfDue(now: now, onFreshValue: { reported.increment() })
        try await wait { counter.calls == 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(counter.calls == 1)
        #expect(reported.calls == 0)
    }

    @Test func staleValueIsNotPublished() async throws {
        let monitor = countingMonitor(Counter())
        monitor.noteDemand()
        monitor.refreshIfDue()
        try await wait { monitor.latest != nil }
        let sampledAt = try #require(monitor.latest?.sampledAt)
        #expect(monitor.fresh(at: sampledAt.addingTimeInterval(60)) == monitor.latest)
        #expect(monitor.fresh(at: sampledAt.addingTimeInterval(91)) == nil)
    }

    @Test func refreshIsThrottledAndRunsInBackground() async throws {
        let counter = Counter()
        let data = plist(["cpu_power": 1000.0])
        let monitor = SoCPowerMonitor(measure: {
            counter.increment()
            return data
        })
        monitor.noteDemand(now: now)
        monitor.refreshIfDue(now: now)
        monitor.refreshIfDue(now: now.addingTimeInterval(5))
        for _ in 0..<50 where monitor.latest == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(monitor.latest?.cpuWatts == 1)
        #expect(counter.calls == 1)
        monitor.refreshIfDue(now: now.addingTimeInterval(31))
        for _ in 0..<50 where counter.calls < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(counter.calls == 2)
    }
}
