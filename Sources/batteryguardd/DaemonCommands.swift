import Foundation
import BatteryGuardShared

/// Kommandozeile des Dienstes.
enum BGDaemonArguments {
    static let usage = "Verwendung: batteryguardd [--dry-run | --once | --restore | --restore-system-limit | "
        + "--check-config-service | --dump-keys [Präfix …]]"
    private static let known: Set<String> = [
        "--check-config-service", "--restore-system-limit", "--dump-keys", "--once", "--restore", "--dry-run",
    ]

    /// Erste unbekannte Option, sonst nil. `arguments` enthält argv[0]; nach `--dump-keys` folgen Präfixe.
    static func unknownOption(in arguments: [String]) -> String? {
        var prefixesAllowed = false
        for argument in arguments.dropFirst() {
            if known.contains(argument) {
                if argument == "--dump-keys" { prefixesAllowed = true }
            } else if !prefixesAllowed || argument.hasPrefix("--") {
                return argument
            }
        }
        return nil
    }
}

/// Grundlage für `BGStatus.releasedAll`: Schalter und macOS-Limit zurückgegeben (`decision.released`),
/// Energiemodi zurückgesetzt und keine Merkdatei mehr offen. Wie bei `--restore` zählt die MagSafe-LED nicht.
enum BGRelease {
    static func releasedAll(decision: ControllerDecision, powerMode: PowerModeController,
                            fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Bool {
        decision.released && powerMode.isReleased && BGOpenRecord.open(fileExists: fileExists).isEmpty
    }
}

/// `--restore`: nimmt zurück, was der Dienst verstellt haben kann (für die Deinstallation).
enum BGDaemonRestore {
    /// `hardware` ist nil, wenn AppleSMC nicht erreichbar ist. Sonst sähe jeder Schlüssel „nicht
    /// vorhanden“ aus und der Erfolg wäre falsch; Schlafsperre und Energiemodi werden trotzdem
    /// zurückgesetzt. Über den Erfolg entscheiden Schalter, Schlafsperre und Energiemodi, nicht
    /// die MagSafe-LED.
    static func run(hardware: ChargeHardware?, sleepGuard: ClamshellSleepGuard, powerMode: PowerModeController,
                    log: (String) -> Void, warn: (String) -> Void) -> Bool {
        var switchesRestored = false
        if let hardware {
            let result = hardware.restoreSwitchesAndLED()
            switchesRestored = result.switches
            if !result.led { warn("Warnung: MagSafe-LED konnte nicht zurückgesetzt werden.") }
        } else {
            warn("AppleSMC nicht erreichbar; Laden und Netzteil wurden nicht zurückgesetzt.")
        }
        let sleepRestored = sleepGuard.recoverAfterCrash(logger: log)
        if !sleepRestored { warn("Schlafsperre noch aktiv; von Hand: sudo pmset -a disablesleep 0") }
        // Von B-Guard umgestellte Energiemodi gehen auf den Wert vor dem ersten Eingriff zurück.
        powerMode.restoreSaved(dryRun: false, logger: log)
        if powerMode.hasSavedLevels { warn("Energiemodus konnte nicht zurückgesetzt werden.") }
        return switchesRestored && sleepRestored && !powerMode.hasSavedLevels
    }
}
