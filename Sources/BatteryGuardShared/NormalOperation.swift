import Foundation

public extension BGConfig {
    /// „Alles auf Normalbetrieb“: Schutz aus, keine Sonderaktionen und Energiesparregeln, alle Zeitpläne
    /// deaktiviert (nicht gelöscht). Grenzen, Profile und übrige Einstellungen bleiben.
    func restoredToNormal() -> BGConfig {
        var next = self
        next.enabled = false
        next.chargeToFullOnce = false
        next.fullChargeUntil = nil
        next.specialChargePlan = nil
        next.travelReadyAt = nil
        next.pauseUntil = nil
        next.manualOverrideUntil = nil
        next.awakeUntilLimitUntil = nil
        next.lowPowerModeRule = .off
        next.highPowerModeRule = .off
        next.magsafeLedOff = false
        for index in next.scheduledTasks.indices { next.scheduledTasks[index].enabled = false }
        // Entfernt auch die Anforderungs-IDs und spiegelt das alte Low-Power-Feld.
        return next.sanitized()
    }
}

/// Merkdateien des Dienstes: Solange eine liegt, schuldet B-Guard macOS noch eine Rücknahme.
/// `scripts/uninstall-daemon.sh` prüft dieselben drei.
public enum BGOpenRecord: String, CaseIterable, Sendable {
    case systemLimit = "system-limit-original.json"
    case powerMode = "powermode-before.json"
    case sleepDisabled = "sleep-disabled.marker"

    public var path: String { BGPaths.directory + "/" + rawValue }

    public var title: String {
        switch self {
        case .systemLimit: BGLocalized("macOS-Ladelimit")
        case .powerMode: BGLocalized("Energiemodus")
        case .sleepDisabled: BGLocalized("Schlafsperre")
        }
    }

    public static func open(fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [BGOpenRecord] {
        allCases.filter { fileExists($0.path) }
    }
}

/// Bewertet, ob der Dienst den Normalbetrieb wirklich hergestellt hat.
public enum BGNormalOperation {
    /// Meldung des Dienstes, wenn das eigene macOS-Limit nicht zurückgeschrieben werden konnte.
    public static let restoreFailedMessage = "Eigenes macOS-Ladelimit konnte nicht wiederhergestellt werden – bitte unter Systemeinstellungen → Batterie prüfen"

    /// Meldung des Dienstes, wenn AppleSMC einen Schreibzugriff abgelehnt hat.
    public static let controlFailedMessage = "SMC-Steuerung fehlgeschlagen – Ladezustand konnte nicht angewendet werden"

    /// „Schutz an“ aus dem IT-Profil gilt unabhängig von den gespeicherten Einstellungen.
    public static var forcedProtectionMessage: String {
        BGLocalized("Deine IT schreibt vor, dass der Schutz an bleibt. B-Guard steuert das Laden weiter.")
    }

    public enum Progress: Equatable, Sendable {
        case waiting, confirmed
        case failed(String)
    }

    /// Bestätigt wird nur, was der Dienst selbst als zurückgegeben meldet (`releasedAll`), und nur in einem
    /// Status, der nach der Aktion geschrieben wurde.
    public static func progress(_ status: BGStatus, requestedAt: Date) -> Progress {
        if status.managedPolicy?.protectionEnabled == true { return .failed(forcedProtectionMessage) }
        guard status.updatedAt > requestedAt else { return .waiting }
        if status.releasedAll == true { return .confirmed }
        for message in [restoreFailedMessage, controlFailedMessage] where status.message?.contains(message) == true {
            return .failed(BGLocalized(message))
        }
        return .waiting
    }
}
