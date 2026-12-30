import Foundation

/// Merkt sich den letzten Durchlauf der Regelschleife. `now` ist `ProcessInfo.systemUptime`: Die steht
/// im Schlaf still, daher zählt nur wache Zeit.
final class TickWatchdog: @unchecked Sendable {
    static let limit: TimeInterval = 300

    private let limit: TimeInterval
    private let lock = NSLock()
    private var lastBeat: TimeInterval

    init(limit: TimeInterval = TickWatchdog.limit, now: TimeInterval) {
        self.limit = limit
        lastBeat = now
    }

    func beat(now: TimeInterval) {
        lock.withLock { lastBeat = now }
    }

    func isStalled(now: TimeInterval) -> Bool {
        lock.withLock { now - lastBeat > limit }
    }
}

/// Letzter Ausweg bei hängender Regelschleife: zurücksetzen und beenden, launchd startet den Dienst neu.
enum StallRecovery {
    /// `restore` läuft auf einem eigenen Thread. Kehrt es nicht innerhalb von `deadline` Sekunden zurück,
    /// wird trotzdem beendet. Die Frist beginnt, bevor `restore` irgendetwas tut.
    static func run(restore: @escaping @Sendable () -> Void, deadline: TimeInterval, exit: (Int32) -> Void) {
        let end = DispatchTime.now() + deadline
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            restore()
            done.signal()
        }
        _ = done.wait(timeout: end)
        exit(70)
    }

    /// Vor dem Beenden: Schalter und LED wie bei `--restore`, dann die Schlafsperre wie nach einem Absturz.
    /// Protokolliert wird erst danach, damit ein blockiertes Log-Volume die Hardware nicht aufhält.
    /// `hardware` liefert nil, wenn AppleSMC nicht erreichbar ist.
    static func restoreHardware(dryRun: Bool, hardware: () -> ChargeHardware?, sleepGuard: ClamshellSleepGuard,
                                report: (String) -> Void) {
        var notes = ["Seit über \(Int(TickWatchdog.limit)) s kein Durchlauf – Dienst wird beendet und von launchd neu gestartet."]
        if !dryRun {
            if let smc = hardware() {
                notes.append(smc.restoreSwitchesAndLED().switches ? "Laden an, Netzteil verbunden."
                    : "Laden und Netzteil konnten nicht vollständig zurückgesetzt werden.")
            } else {
                notes.append("AppleSMC nicht erreichbar; Laden und Netzteil wurden nicht zurückgesetzt.")
            }
            // Der Logger meldet sich nur, wenn eine Marker-Datei da war.
            var lockFound = false
            let lifted = sleepGuard.recoverAfterCrash(logger: { _ in lockFound = true })
            if lockFound { notes.append(lifted ? "Schlafsperre aufgehoben." : "Schlafsperre konnte nicht aufgehoben werden.") }
        }
        notes.forEach(report)
    }
}
