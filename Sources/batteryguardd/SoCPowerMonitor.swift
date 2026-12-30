import Foundation
import BatteryGuardShared

/// Misst die SoC-Leistung mit Apples `powermetrics` (benötigt root) im Hintergrund.
/// Gemessen wird nur, solange jemand den Wert anzeigt.
/// Der Regeltakt liest nur den letzten Wert und wartet nie auf eine Messung.
final class SoCPowerMonitor: @unchecked Sendable {
    static let interval: TimeInterval = 30
    /// So lange nach der letzten Anfrage wird weiter gemessen.
    static let demandWindow: TimeInterval = 90

    private let queue = DispatchQueue(label: "com.batteryguard.socpower", qos: .utility)
    private let lock = NSLock()
    private var latestValue: BGSoCPower?
    private var running = false
    private var lastStart: Date?
    private var lastDemand: Date?
    private let measure: () -> Data?

    init(measure: @escaping () -> Data? = SoCPowerMonitor.runPowermetrics) {
        self.measure = measure
    }

    var latest: BGSoCPower? {
        lock.lock(); defer { lock.unlock() }
        return latestValue
    }

    /// Letzter Wert, solange er frisch ist; nach einer Messpause lieber keiner als ein alter.
    func fresh(at date: Date = Date()) -> BGSoCPower? {
        latest.flatMap { $0.isFresh(at: date) ? $0 : nil }
    }

    /// Jemand zeigt die SoC-Leistung gerade an.
    func noteDemand(now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        lastDemand = now
    }

    /// Misst nur bei aktuellem Bedarf und höchstens alle 30 Sekunden; laufende Messungen werden nicht verdoppelt.
    /// `onFreshValue` folgt nur, wenn es vorher keinen frischen Wert gab und die Messung einen liefert.
    @discardableResult
    func refreshIfDue(now: Date = Date(), onFreshValue: (@Sendable () -> Void)? = nil) -> Bool {
        lock.lock()
        guard !running, lastDemand.map({ now.timeIntervalSince($0) <= Self.demandWindow }) == true,
              lastStart.map({ now.timeIntervalSince($0) >= Self.interval }) ?? true else {
            lock.unlock(); return false
        }
        running = true
        lastStart = now
        let hadFreshValue = latestValue?.isFresh(at: now) == true
        lock.unlock()
        queue.async { [self] in
            let value = measure().flatMap { Self.parse($0, sampledAt: Date()) }
            lock.lock()
            latestValue = value
            running = false
            lock.unlock()
            if value != nil && !hadFreshValue { onFreshValue?() }
        }
        return true
    }

    static func runPowermetrics() -> Data? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/powermetrics")
        process.arguments = ["-n", "1", "-i", "1000", "-s", "cpu_power,gpu_power,ane_power", "-f", "plist"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .utility
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? data : nil
        } catch { return nil }
    }

    /// powermetrics trennt Plist-Datensätze mit NUL und meldet Leistung in Milliwatt.
    static func parse(_ data: Data, sampledAt: Date) -> BGSoCPower? {
        let cleaned = Data(data.filter { $0 != 0 })
        guard let plist = try? PropertyListSerialization.propertyList(from: cleaned, format: nil) as? [String: Any],
              let processor = plist["processor"] as? [String: Any] else { return nil }
        func watts(_ key: String) -> Double? { (processor[key] as? NSNumber).map { $0.doubleValue / 1000 } }
        let power = BGSoCPower(sampledAt: sampledAt, cpuWatts: watts("cpu_power"),
                               gpuWatts: watts("gpu_power"), aneWatts: watts("ane_power"))
        return power.socWatts == nil ? nil : power
    }
}
