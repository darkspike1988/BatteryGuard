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

/// Bewertet, ob der Dienst den Normalbetrieb wirklich hergestellt hat.
public enum BGNormalOperation {
    /// Meldung des Dienstes, wenn das eigene macOS-Limit nicht zurückgeschrieben werden konnte.
    public static let restoreFailedMessage = "Eigenes macOS-Ladelimit konnte nicht wiederhergestellt werden – bitte unter Systemeinstellungen → Batterie prüfen"

    /// „Schutz an“ aus dem IT-Profil gilt unabhängig von den gespeicherten Einstellungen.
    public static var forcedProtectionMessage: String {
        BGLocalized("Deine IT schreibt vor, dass der Schutz an bleibt. B-Guard steuert das Laden weiter.")
    }

    /// Ein Durchlauf, der beim Speichern schon lief, meldet noch den alten Stand.
    static let settleTime: TimeInterval = 5

    public enum Progress: Equatable, Sendable {
        case waiting, confirmed
        case failed(String)
    }

    public static func progress(_ status: BGStatus, requestedAt: Date) -> Progress {
        if status.managedPolicy?.protectionEnabled == true { return .failed(forcedProtectionMessage) }
        guard status.updatedAt.timeIntervalSince(requestedAt) >= settleTime else { return .waiting }
        if status.message?.contains(restoreFailedMessage) == true { return .failed(BGLocalized(restoreFailedMessage)) }
        // Am Akku meldet der Dienst auch bei ausgeschaltetem Schutz „Batteriebetrieb“.
        return status.state == .disabled || status.state == .onBattery ? .confirmed : .waiting
    }
}
