import Foundation
import UserNotifications
import BatteryGuardShared

/// Jede Auffälligkeit höchstens einmal melden, bis sie verschwindet. „Netzteil liefert keinen Strom“
/// erst nach zwei Messungen in Folge mit mindestens 10 s Abstand: Im Hintergrund sieht die Prüfung einzelne
/// Messwerte, und ein einzelner, etwa direkt nach dem Anstecken, belegt noch nichts.
struct AnomalyNotificationPolicy {
    private var notified: Set<String> = []
    private var firstMissingPowerSample: Date?

    /// `sampledAt` unterscheidet Messungen: Derselbe Messwert zählt nicht doppelt.
    mutating func anomaliesToNotify(_ anomalies: [BGChargeAnomaly], sampledAt: Date?) -> [BGChargeAnomaly] {
        var confirmed = anomalies
        if !anomalies.contains(.externalPowerMissing) {
            firstMissingPowerSample = nil
        } else {
            firstMissingPowerSample = firstMissingPowerSample ?? sampledAt
            let gap = firstMissingPowerSample.flatMap { sampledAt?.timeIntervalSince($0) } ?? 0
            if gap < 10 { confirmed.removeAll { $0 == .externalPowerMissing } }
        }
        let new = confirmed.filter { !notified.contains(Self.key($0)) }
        notified = Set(confirmed.map(Self.key))
        return new
    }

    private static func key(_ anomaly: BGChargeAnomaly) -> String {
        switch anomaly {
        case .overLimit: "overLimit"
        case .appleCalibration: "appleCalibration"
        case .externalPowerMissing: "externalPowerMissing"
        }
    }
}

@MainActor
final class NotificationManager: Sendable {
    static let shared = NotificationManager()
    
    private var lowBatteryPolicy = LowBatteryWarningPolicy()
    private var didNotifyUpperLimit: Bool = false
    private var didNotifyHeat: Bool = false
    private var anomalyPolicy = AnomalyNotificationPolicy()
    private var didNotifyThermal: Bool = false
    private var coldCharging = BGColdChargingPolicy()

    private enum Key {
        static let lastFullCharge = "bg.lastFullChargeAt"
        static let lastCalibrationReminder = "bg.lastCalibrationReminderAt"
        static let lastWeeklyReport = "bg.lastWeeklyReportAt"
        static let lastHealthAlert = "bg.lastHealthAlertAt"
        static let lastCapabilityChange = "bg.lastCapabilityChangeAt"
        static let appleCareReminderFor = "bg.appleCareReminderFor"
    }
    static let calibrationInterval: TimeInterval = 42 * 86400
    static let calibrationRepeat: TimeInterval = 14 * 86400
    static let weeklyInterval: TimeInterval = 7 * 86400

    private init() {}

    /// Einzelne Mitteilung, etwa für fehlgeschlagene URL-Befehle.
    func notify(title: String, body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        send(title: title, body: body)
    }
    
    func checkNotifications(status: BGStatus, config: BGConfig) {
        // UNUserNotificationCenter nur verwenden, wenn Bundle-ID vorhanden, sonst still ignorieren
        guard Bundle.main.bundleIdentifier != nil else { return }
        
        let preferences = UserDefaults.standard
        let lowEnabled = preferences.object(forKey: "bg.notifyLow") as? Bool ?? true
        let limitEnabled = preferences.object(forKey: "bg.notifyLimit") as? Bool ?? false
        let heatEnabled = preferences.object(forKey: "bg.notifyHeat") as? Bool ?? true
        let lowThreshold = LowBatteryWarningPolicy.threshold(from: preferences)
        let config = config.effective(at: Date())
        if let temperature = status.temperatureCelsius {
            let threshold = Double(config.heatProtectionCelsius > 0 ? config.heatProtectionCelsius : 40)
            if temperature > threshold, heatEnabled, !didNotifyHeat {
                didNotifyHeat = true
                send(title: L("Akku ist warm"), body: L("Aktuell %.1f °C. Prüfe Belüftung und Hitzeschutz.", temperature))
            } else if temperature < threshold - 2 { didNotifyHeat = false }
        }
        if heatEnabled, coldCharging.shouldWarn(temperatureCelsius: status.temperatureCelsius,
                                                charging: status.pluggedIn && status.isChargingHardware),
           let temperature = status.temperatureCelsius {
            send(title: L("Akku ist kalt"),
                 body: L("Aktuell %.1f °C. Laden unter 10 °C belastet den Akku stärker. Lass den Mac nach Möglichkeit erst warm werden.", temperature))
        }
        // Öffentliche Systemthermik (ProcessInfo.thermalState) ergänzt die Akkutemperatur.
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical:
            if heatEnabled, status.pluggedIn, !didNotifyThermal {
                didNotifyThermal = true
                send(title: L("Mac ist stark erwärmt"),
                     body: L("macOS meldet hohe Systemwärme. Laden erzeugt zusätzliche Wärme im Akku; sorge für Belüftung oder aktiviere den Hitzeschutz."))
            }
        case .nominal: didNotifyThermal = false
        default: break
        }

        let calibrationEnabled = preferences.object(forKey: "bg.notifyCalibration") as? Bool ?? true
        if status.hasBatteryPercent {
            checkCalibration(status: status, enabled: calibrationEnabled, preferences: preferences)
        }

        let healthEnabled = preferences.object(forKey: "bg.notifyHealth") as? Bool ?? true
        checkBatteryHealth(status: status, enabled: healthEnabled, preferences: preferences)

        checkCapabilityChange(status: status, preferences: preferences)
        guard status.hasBatteryPercent && status.hasExternalPower else { return }
        let onBattery = !status.pluggedIn || status.state == .onBattery
        
        // 1. Bei Akkubetrieb <= lowBatteryThreshold: 'Akku bei X % – bitte laden'
        if lowBatteryPolicy.evaluate(
            percent: status.percent,
            onBattery: onBattery,
            threshold: lowThreshold,
            enabled: lowEnabled
        ) {
            send(
                title: "B-Guard",
                body: L("Akku bei %lld %% – bitte laden", status.percent)
            )
        }
        
        // 2. Beim Erreichen von upperLimit am Netzteil: 'Limit erreicht'
        if status.pluggedIn {
            let reachedUpper = config.enabled && config.mode != .native && config.mode != .direct && !config.chargeToFullOnce && status.percent >= config.upperLimit
            if reachedUpper {
                if !didNotifyUpperLimit, limitEnabled {
                    didNotifyUpperLimit = true
                    send(
                        title: "B-Guard",
                        body: L("Limit erreicht")
                    )
                }
            } else if status.percent < config.upperLimit - 2 {
                didNotifyUpperLimit = false
            }
        } else {
            // Netzteil getrennt: Limit-Warnung zurücksetzen
            didNotifyUpperLimit = false
        }
    }
    
    func checkAnomalies(status: BGStatus, config: BGConfig, powerFlow: BGPowerFlowSample?) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        guard UserDefaults.standard.object(forKey: "bg.notifyAnomalies") as? Bool ?? true else { return }
        let fresh = powerFlow.flatMap { $0.isFresh() ? $0 : nil }
        let anomalies = BGChargeAnomaly.evaluate(status: status, config: config,
                                                 inputWatts: fresh?.inputWatts, batteryWatts: fresh?.batteryWatts)
        for anomaly in anomalyPolicy.anomaliesToNotify(anomalies, sampledAt: fresh?.sampledAt) {
            switch anomaly {
            case .overLimit(let percent, let limit):
                send(title: L("Über das Limit geladen"),
                     body: L("Der Akku steht bei %lld %%, das Ziel bei %lld %%. Das kann nach dem Ausschalten, im Schlaf ohne Dienst oder durch macOS passieren. B-Guard regelt wieder auf das Ziel.", percent, limit))
            case .appleCalibration:
                send(title: L("macOS kalibriert den Akku"),
                     body: L("macOS setzt das Ladelimit vorübergehend aus und lädt auf 100 %, um den Ladestand neu zu schätzen. Das ist kein Fehler; danach gilt wieder dein Ziel."))
            case .externalPowerMissing:
                send(title: L("Netzteil liefert keinen Strom"),
                     body: L("Ein Netzteil ist gemeldet, der Mac läuft aber vom Akku. Manche USB-C-Monitore und Docks liefern zeitweise keine Leistung. Monitor oder Kabel kurz trennen und neu verbinden."))
            }
        }
    }

    private func checkCapabilityChange(status: BGStatus, preferences: UserDefaults) {
        guard let change = status.capabilityChange else { return }
        let last = preferences.object(forKey: Key.lastCapabilityChange) as? Date
        guard last.map({ change.detectedAt > $0 }) ?? true else { return }
        preferences.set(change.detectedAt, forKey: Key.lastCapabilityChange)
        send(title: L("Ladesteuerung hat sich geändert"),
             body: L("Nach einem Update erkennt B-Guard: %@. Prüfe in der Übersicht, welcher Steuerungsweg jetzt gilt.",
                     change.changes.map { StatusMessageLocalizer.localized($0) }.joined(separator: "; ")))
    }

    private func checkCalibration(status: BGStatus, enabled: Bool, preferences: UserDefaults) {
        let now = Date()
        guard let lastFull = preferences.object(forKey: Key.lastFullCharge) as? Date else {
            preferences.set(now, forKey: Key.lastFullCharge)
            return
        }
        if status.percent >= 99, status.pluggedIn {
            // Minutengenau reicht: nicht bei jeder Statusabfrage in UserDefaults schreiben.
            if now.timeIntervalSince(lastFull) >= 60 { preferences.set(now, forKey: Key.lastFullCharge) }
            return
        }
        guard enabled, now.timeIntervalSince(lastFull) >= Self.calibrationInterval else { return }
        let lastReminder = preferences.object(forKey: Key.lastCalibrationReminder) as? Date ?? .distantPast
        guard now.timeIntervalSince(lastReminder) >= Self.calibrationRepeat else { return }
        preferences.set(now, forKey: Key.lastCalibrationReminder)
        send(title: L("Zeit für eine Vollladung"),
             body: L("Seit %lld Wochen wurde keine Vollladung beobachtet. Eine gelegentliche Vollladung kann die Ladestandsschätzung unterstützen. B-Guard startet sie nicht automatisch.", Int(now.timeIntervalSince(lastFull) / (7 * 86400))))
    }

    private func checkBatteryHealth(status: BGStatus, enabled: Bool, preferences: UserDefaults) {
        guard let health = status.healthPercent else { return }
        let threshold = BatteryHealthAlertPolicy.threshold(from: preferences)
        if health >= threshold {
            if preferences.object(forKey: Key.lastHealthAlert) != nil {
                preferences.removeObject(forKey: Key.lastHealthAlert)
            }
            return
        }
        guard enabled else { return }
        let last = preferences.object(forKey: Key.lastHealthAlert) as? Date
        guard BatteryHealthAlertPolicy.shouldNotify(healthPercent: health, threshold: threshold,
                                                    lastSent: last, now: Date()) else { return }
        preferences.set(Date(), forKey: Key.lastHealthAlert)
        send(title: L("Akku wartungsbedürftig"),
             body: L("Die geschätzte Akkukapazität liegt bei %lld %% (Grenze %lld %%). Ein Akkutausch oder eine Wartung kann sinnvoll sein. Das ist keine Hardwarediagnose.",
                     health, threshold))
    }

    func checkWeeklyReport(samples: [BGHistorySample]) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let preferences = UserDefaults.standard
        guard preferences.object(forKey: "bg.notifyWeekly") as? Bool ?? false else { return }
        let now = Date()
        guard let last = preferences.object(forKey: Key.lastWeeklyReport) as? Date else {
            preferences.set(now, forKey: Key.lastWeeklyReport)
            return
        }
        guard now.timeIntervalSince(last) >= Self.weeklyInterval else { return }
        let report = BGHistory.weeklyReport(samples, now: now)
        guard report.sampleCount >= 60 else { return }
        preferences.set(now, forKey: Key.lastWeeklyReport)
        let hours = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"),
                           report.summary.observedSeconds / 3600)
        let high = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"),
                          report.summary.highChargeSeconds / 3600)
        let hot = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"),
                         report.summary.hotSeconds / 3600)
        send(title: L("Dein Wochenbericht"),
             body: L("Aufgezeichnet: %@ h · ab 90 %%: %@ h · ab 40 °C: %@ h · Volllade-Tage: %lld",
                     hours, high, hot, report.fullChargeDays))
    }

    func requestAuthorization() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Einmal je eingetragenem Enddatum, wenn der Akku vor Ablauf von AppleCare+ unter 80 % fallen dürfte.
    func checkAppleCare(days: [BGCapacityDay], status: BGStatus) {
        guard Bundle.main.bundleIdentifier != nil,
              let end = ReplacementForecastView.appleCareEndDate() else { return }
        let defaults = UserDefaults.standard
        guard defaults.double(forKey: Key.appleCareReminderFor) != end.timeIntervalSince1970 else { return }
        let forecast = BGReplacementForecast.evaluate(days: days, currentCycles: status.cycleCount, cycleLimit: nil,
                                                      appleCareEnd: end, limitChange: LimitChangeStore.current())
        guard forecast.appleCareReminderDue else { return }
        defaults.set(end.timeIntervalSince1970, forKey: Key.appleCareReminderFor)
        send(title: L("AppleCare endet bald"),
             body: L("Der Schutz endet am %@, und die Akkukapazität liegt nahe an 80 %%. Lass den Akku vorher prüfen.",
                     end.formatted(date: .abbreviated, time: .omitted)))
    }

    func notifySleepDrain(_ report: BGSleepReport) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let session = report.session
        var body = L("Im Schlaf %lld Prozentpunkte in %@ verloren (%.1f %%/h).", session.drainPoints,
                     SleepReportView.durationText(session.duration), session.drainPerHour)
        if let top = session.darkWakeReasons.first {
            body += " " + L("Häufigster Aufweckgrund: %@.", SleepReportView.reasonText(top.reason))
        }
        send(title: L("Ungewöhnlicher Verbrauch im Schlaf"), body: body)
    }

    private func send(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                print("Notification dispatch error: \(error.localizedDescription)")
            }
        }
    }
}
