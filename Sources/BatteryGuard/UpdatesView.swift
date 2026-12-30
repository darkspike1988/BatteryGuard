import SwiftUI
import AppKit

struct ChangeEntry: Identifiable {
    var id: String { version }
    let version: String
    let title: String
    let changes: [String]
    static let history: [ChangeEntry] = [
        .init(version: "0.9.1", title: "Absichern und aufräumen", changes: [
            "„Alles auf Normalbetrieb“ und Warnung, wenn AlDente, BatFi oder batt ebenfalls das Laden steuern.",
            "„Schutz aus“ gibt dein eigenes macOS-Ladelimit zurück; beim Entfernen des Dienstes bleibt nach einem Fehler alles für einen neuen Versuch erhalten.",
            "Hängt der Dienst, gibt er Netzteil und Laden frei und startet neu.",
            "Fehler beim Laden im Schlaf sowie beim Hitze- und Kälteschutz behoben.",
            "Weniger Verbrauch: SoC-Leistung nur, solange sie angezeigt wird; der verschlüsselte Verlauf wird nicht mehr minütlich neu geschrieben.",
            "Neues Format für den verschlüsselten Verlauf: Versionen bis 0.9.0 halten ihn für beschädigt, legen ihn als history-recovery-* ab und beginnen leer.",
            "Erstmals sichtbar und noch nicht am Gerät abgenommen: die Auswahl „macOS-Limit“, „Einmal entladen · experimentell“, die Sperre durch IT-Vorgaben sowie Hinweise zu Apples Kalibrierung und geänderten Fähigkeiten.",
            "Ein abgebrochenes Dienstupdate startet den bisherigen Dienst wieder.",
            "Hintergrunddienst 0.9.1 erforderlich."
        ]),
        .init(version: "0.9.0", title: "Auswerten und verwalten", changes: [
            "Lebensdauer-Analyse mit Temperaturbereich, Ladebereichen, Lade-/Entladeleistung, Kapazitäts- und Zyklustrend; PDF-Bericht.",
            "Akkustände verbundener Bluetooth-Geräte in der Diagnose.",
            "Vorgaben und Sperre per Konfigurationsprofil für die IT; Einstellungen sichern und wiederherstellen.",
            "Minutenverlauf optional verschlüsselt (AES-256-GCM, Schlüssel im Schlüsselbund).",
            "Ziele unter 80 % setzt B-Guard jetzt direkt als macOS-Limit statt über den Netzteil-Schalter; der Pendelmodus und die eigene Kalibrierung sind entfernt.",
            "Neu aus dem Hauptzweig: „Warum lädt mein Mac so?“, Schlafbericht, Ladeketten-Check, Austauschprognose mit AppleCare-Erinnerung.",
            "Hintergrunddienst 0.9.0 erforderlich."
        ]),
        .init(version: "0.8.0", title: "Automatisch und persönlich", changes: [
            "Zeitplan-Vorlagen: Montag früh voll, Wochenende voll, Spitzenlastzeit; Aufgabenverlauf löschen.",
            "Befehle über bguard:// und im Terminal, Kurzbefehle für Ladelimit und MagSafe-LED, globale Tastenkürzel.",
            "Ladeprofile je WLAN, eigene Menüleistenanzeige auf Akku, Symbol ausblendbar, Hardware-Ladestand als Zusatzwert.",
            "Stile für das Menüfenster, Hell/Dunkel und Akzentfarbe, Profilvorschlag bei der Einrichtung, Restlaufzeit aus dem Durchschnitt.",
            "Hintergrunddienst 0.8.0 erforderlich."
        ]),
        .init(version: "0.7.0", title: "Mehr Steuerung auf macOS 27", changes: [
            "macOS-Limit: Ziele unter 80 % optional über den Netzteil-Schalter halten; das macOS-Limit bleibt Sicherheitsnetz.",
            "Einmal entladen auf eine macOS-Stufe: Die Firmware entlädt am Netzteil (experimentell).",
            "Wachhalten bis zum Limit auch im macOS-Limit-Modus und optional bei geschlossenem Deckel, mit Sicherheitsabschaltung.",
            "Kälteschutz und stummer Ladeton.",
            "Hintergrunddienst 0.7.0 erforderlich. Hardware-Abnahme der neuen Wege steht aus."
        ]),
        .init(version: "0.6.1", title: "Verlässlich auf macOS 27", changes: [
            "Erkennt Apples Akku-Kalibrierung und erklärt, warum macOS dann über das Ziel lädt.",
            "Fähigkeiten mit Firmware-Version in der Diagnose; nach Firmware-Updates meldet B-Guard geänderte Steuerwege.",
            "Mitteilungen bei Laden über das Limit und wenn ein Netzteil oder Monitor keinen Strom liefert.",
            "Hintergrunddienst 0.6.1 erforderlich."
        ]),
        .init(version: "0.6.0", title: "Energie im Blick", changes: [
            "Low Power Mode und High Power Mode getrennt für Akku und Netzteil: nicht steuern, immer, nur auf Akku oder nur am Netzteil.",
            "High Power Mode erscheint nur auf Macs, die ihn anbieten; bei Überschneidung hat Low Power Mode Vorrang.",
            "Diagnose zeigt Netzteil-Angaben und Prozesse mit hoher Energiewirkung, rein lesend und ohne Export von Seriennummer oder Prozessnamen.",
            "Hintergrunddienst 0.6.0 erforderlich. Eine bisherige Low-Power-Automatik wird übernommen."
        ]),
        .init(version: "0.5.0", title: "Was wirklich gilt", changes: [
            "Neues Panel zeigt Ziel, tatsächlich angewendeten Wert, macOS-Limit und erkannten Steuerungsweg.",
            "Akkugesundheit bis zwölf Monate mit Kapazitätsquote, Zyklen und Temperatur; Lücken bleiben sichtbar.",
            "Monitorprofil, Low Power Mode und ein optionaler, zeitlich begrenzter Schlafassistent beim Entladen.",
            "Kalibrierungserinnerung und lokaler Wochenbericht; neue Kurzbefehle für Profil, Top-Up, Pause und wirksames Ziel.",
            "Hintergrunddienst 0.5.0 erforderlich. Hardware-, Kurzbefehle- und Notarisierungsabnahmen bleiben offen."
        ]),
        .init(version: "0.4.2", title: "Drei Sprachen, eine App", changes: [
            "Oberfläche auf Deutsch, Englisch und Russisch; die App folgt der macOS-Systemsprache.",
            "Statusmeldungen des Hintergrunddienstes erscheinen in der gewählten Sprache.",
            "Zahlenformat und Platzhalter bleiben konsistent; Hintergrunddienst 0.4.0 bleibt erforderlich."
        ]),
        .init(version: "0.4.1", title: "Gespeicherte Profile schützen", changes: [
            "Gleichzeitige Profiländerungen werden erkannt, statt neuere Daten zu überschreiben.",
            "Profile direkt neu laden; Lesefehler von beschädigten Daten unterscheiden.",
            "Import sichert den vorherigen Stand unter derselben Dateisperre. Export nach einem Lesefehler meldet einen Fehler.",
            "Hintergrunddienst 0.4.0 bleibt erforderlich. Hardware- und Systemabnahmen bleiben offen."
        ]),
        .init(version: "0.4.0", title: "Messwerte nachvollziehen", changes: [
            "Diagnoseseite für Akku, Systemthermik, CPU, RAM-Kategorien, Swap und Volumekapazität.",
            "Quellen, Einheiten und Datenqualität; fehlende und veraltete Werte bleiben unbekannt.",
            "Kapazitätsquote statt einer allgemeinen Gesundheitsnote. Werte über 100 % bleiben sichtbar.",
            "Freiwillige lokale Kapazitäts-Tageswerte bis zu zwölf Monate, standardmäßig aus.",
            "Geführte Prüffragen, bereinigter Messbericht und authentifizierter REST-Leseendpunkt /api/v1/diagnostics.",
            "Hintergrunddienst 0.4.0 erforderlich. Neue Systemquellen benötigen noch praktische Geräte- und Performance-Abnahme."
        ]),
        .init(version: "0.3.7", title: "Eigene Profile und Zeitpläne", changes: [
            "Benannte Profile mit Bearbeiten, Importvorschau, Sicherung und Export.",
            "Wiederkehrende Aufgaben im Hintergrunddienst mit Zeitzone, Sommerzeit, manueller Übersteuerung und Verlauf.",
            "Top Up bis Abstecken bei separater Ladesteuerung; neue Halte-, Entlade- und Kalibrierungsaktionen bleiben bis zur Hardware-Abnahme gesperrt.",
            "Experimentelle steuernde Kurzbefehle, nächste Aufgabe im Menü und kombinierte Messanzeigen.",
            "Optional bis zum Limit wachhalten, höchstens zwei Stunden; Diagnoseexport ohne persönliche Daten.",
            "Hitzeschutz und konkurrierende Aufträge korrigiert. Hintergrunddienst 0.3.7 erforderlich. System- und Hardware-Abnahmen bleiben offen."
        ]),
        .init(version: "0.3.6", title: "Deine Menükarten", changes: [
            "Messwerte, Energiefluss und Verlauf in eigener Reihenfolge im Menüfenster anzeigen.",
            "Kompakte Darstellung wählen; letzte Verlaufsmessung mit eindeutigem Zeitpunkt.",
            "Experimentelle lesende Kurzbefehle für Akkustatus und Energiefluss als JSON.",
            "Darstellung separat zurücksetzen. Hintergrunddienst 0.3.2 bleibt ausreichend."
        ]),
        .init(version: "0.3.5", title: "Energiefluss verstehen", changes: [
            "Netzteil-Eingang, geschätzte Mac-Leistung und Akku-Ladefluss getrennt anzeigen.",
            "Energiefluss als optionale Karte im Menüfenster; fehlende Messwerte bleiben unbekannt.",
            "Lesender REST-Endpunkt /api/v1/power-flow und JSON-Abfrage für eigene Automatisierung.",
            "Netzteil-Nennleistung und Hardware-Ladestand nur bei verfügbaren Daten. Dienst 0.3.2 bleibt ausreichend."
        ]),
        .init(version: "0.3.4", title: "Dein Symbolstil", changes: [
            "Monochrome Symbolstile: Ladering, Batterie oder Schild.",
            "Darstellung zurücksetzen, ohne Ladeprofil, Mitteilungen, API oder Autostart zu verändern.",
            "Netzteilversorgung, tatsächliches Laden und Entladen in der Statusanzeige unterscheiden.",
            "Hintergrunddienst 0.3.2 weiterhin ausreichend."
        ]),
        .init(version: "0.3.3", title: "Deine Menüleiste", changes: [
            "Menüleistenanzeige wählen: Symbol, Prozent, Akkutemperatur oder Akku-Leistung.",
            "Temperatur, Akku-Leistung und Gesundheit optional direkt im Menüfenster anzeigen.",
            "Niedrigen Akkustand unabhängig vom Ladeprofil melden: einstellbare Warnschwelle von 5 bis 50 %, standardmäßig 20 %.",
            "0 W verständlich erklärt: Akkustrom und gesamter Mac-Verbrauch sind unterschiedliche Messwerte.",
            "UTF-8-JSON für REST-Aktionen; übergroße Update-Downloads während des Transfers abbrechen.",
            "Kein erneutes Dienstupdate nötig, wenn Dienst 0.3.2 bereits installiert ist."
        ]),
        .init(version: "0.3.2", title: "Zuverlässige Ladebefehle", changes: [
            "API-Aktionen werden atomar auf den neuesten gespeicherten Zustand angewandt.",
            "Ein alter Volllade-Abschluss kann neu gestartetes Vollladen oder einen neuen Reiseplan nicht mehr löschen.",
            "Eindeutige Anforderungs-IDs schützen auch erneute Befehle innerhalb derselben Sekunde.",
            "Hintergrunddienst 0.3.2 erforderlich; alte Dienste lehnen neue API-Befehle eindeutig ab."
        ]),
        .init(version: "0.3.1", title: "Lokale Automatisierung", changes: [
            "Optionale REST API: Status, gespeicherte Einstellungen und Verlauf als JSON oder CSV auslesen.",
            "Profile, Schutzpausen, Vollladen und Reiseplanung per separat freigegebenen Steuerbefehlen.",
            "Lokaler Bearer-Token mit Erneuerung, begrenzte Anfragen und Schutz vor widersprüchlichen offenen Änderungen.",
            "App-Update ohne erneute Installation des Hintergrunddienstes 0.3.0."
        ]),
        .init(version: "0.3.0", title: "Zuverlässiger im Alltag", changes: [
            "Zukünftige Reisepläne bleiben beim Beenden manuellen Vollladens erhalten; einheitliche Ladegrenzen und klarere Monitor-Anzeige.",
            "Beschädigten Verlauf sichern und weiter aufzeichnen; Uhrzeitkorrekturen blockieren keine neuen Messpunkte.",
            "Hitzeschutz mit 2 °C Abkühlung vor Wiederfreigabe und stabiler Akkureserve; Monitoränderungen unmittelbar prüfen.",
            "Hardwarezustand regelmäßig nachlesen; Einstellungen über authentifizierte lokale Dienstkommunikation speichern.",
            "Updatefortschritt und Abbrechen, sichtbare Mitteilungsfreigabe und zugängliche Verlaufsauswahl."
        ]),
        .init(version: "0.2.3", title: "Updates & Neuigkeiten", changes: [
            "Automatische Updateprüfung höchstens täglich über GitHub, abschaltbar und ohne Konto.",
            "DMG direkt laden, per SHA-256 prüfen und öffnen.",
            "Neue Versionen mit Änderungen und Verbesserungen in der App anzeigen; Changelog auch offline verfügbar.",
            "App-Updates verlangen nur dann ein Dienstupdate, wenn dessen Funktionen tatsächlich benötigt werden."
        ]),
        .init(version: "0.2.2", title: "Hallo, B-Guard", changes: [
            "Neuer Name für App und DMG; Einstellungen und Verlauf bleiben erhalten.",
            "Gemeinsame Dateisperren und Zusammenführen paralleler Einstellungsänderungen.",
            "Ladesteuerung vor dem Schlafen freigeben und nach dem Aufwachen neu prüfen.",
            "Akkuleistung verständlicher erklärt; einzelne Verlaufspunkte nach Lücken bleiben sichtbar.",
            "Neue kostenlose Open-Source-Website mit direktem DMG-Download."
        ]),
        .init(version: "0.2.1", title: "Externer Monitor", changes: [
            "Netzteil bleibt bei externem Monitor oder geschlossenem Deckel verbunden.",
            "Keine System-Schlafsperre durch B-Guard mehr.",
            "Ohne separate Ladesperre übernimmt macOS im Monitorbetrieb das Limit."
        ]),
        .init(version: "0.2.0", title: "Ein Akkuplan für deinen Alltag", changes: [
            "Ladeprofile, Reiseplanung, zeitliche Schutzpausen und einmaliges Vollladen.",
            "Sieben Tage lokaler Messverlauf mit Temperatur, Leistung, Auswertung und CSV-Export.",
            "Native macOS-Oberfläche, grauweißes Icon und DMG-Installation.",
            "Verbesserte Hardware-Erkennung, Fehleranzeigen und Regressionstests."
        ])
    ]
}

struct UpdatesView: View {
    @Bindable var updates: UpdateStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                BGSectionHeading(title: "Updates & Neuigkeiten", subtitle: "B-Guard bleibt in Bewegung.")
                BGPanel {
                    VStack(alignment: .leading, spacing: 14) {
                        LabeledContent("Installierte App", value: updates.currentVersion)
                        LabeledContent("Erforderlicher Dienst für diese App", value: AppVersion.requiredDaemon)
                        if let release = updates.release {
                            LabeledContent("Aktuelle Veröffentlichung", value: release.version)
                        }
                        if updates.isDownloading {
                            ProgressView(value: Double(updates.downloadBytes), total: Double(max(1, updates.downloadTotal)))
                            HStack {
                                Text(L("%@ von %@", ByteCountFormatter.string(fromByteCount: updates.downloadBytes, countStyle: .file), ByteCountFormatter.string(fromByteCount: updates.downloadTotal, countStyle: .file)))
                                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                Spacer()
                                Button("Download abbrechen") { updates.cancelDownload() }
                            }
                        }
                        HStack {
                            Button(L(updates.isChecking ? "Wird geprüft …" : "Nach Updates suchen")) {
                                Task { await updates.check() }
                            }.disabled(updates.isChecking || updates.isDownloading)
                            if updates.updateAvailable {
                                Button(L(updates.isDownloading ? "Wird geladen …" : "Update laden und öffnen")) {
                                    Task { await updates.downloadAndOpen() }
                                }.buttonStyle(.borderedProminent)
                                    .disabled(updates.isChecking || updates.isDownloading || updates.release?.safeDownload == nil)
                            }
                            if updates.isChecking || updates.isDownloading { ProgressView().controlSize(.small) }
                        }
                        if let message = updates.message {
                            Text(message).font(.callout).foregroundStyle(updates.isError ? Color.orange : Color.secondary)
                                .textSelection(.enabled)
                        }
                        if let checked = updates.checkedAt {
                            Text(L("Zuletzt erfolgreich geprüft: %@", checked.formatted(date: .abbreviated, time: .shortened)))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let downloaded = updates.downloadedURL {
                            Button("Download im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([downloaded]) }
                        }
                        Link("Veröffentlichungen auf GitHub ↗", destination: URL(string: "https://github.com/darkspike1988/BatteryGuard/releases")!)
                        Toggle("Automatisch nach Updates suchen", isOn: $updates.automaticChecksEnabled)
                        Text("Die automatische Prüfung kontaktiert GitHub höchstens täglich und lässt sich abschalten. Manuelle Prüfungen sind jederzeit möglich. Der Download bleibt eine DMG: App beenden, auf Programme ziehen und ersetzen. Deine Einstellungen und dein Verlauf bleiben erhalten.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let release = updates.release, updates.updateAvailable, let body = release.body, !body.isEmpty {
                    BGPanel {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(L("Neu in %@", release.version)).font(.headline)
                            Text(body).font(.callout).textSelection(.enabled)
                        }
                    }
                }
                Text("Versionshistorie").font(.title2.weight(.semibold))
                ForEach(ChangeEntry.history) { entry in
                    BGPanel {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text(L(entry.title)).font(.headline)
                                Spacer()
                                Text(entry.version).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            ForEach(entry.changes, id: \.self) { change in
                                HStack(alignment: .top, spacing: 10) {
                                    Text("•").foregroundStyle(.secondary)
                                    Text(L(change)).font(.callout).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
            }.padding(28).frame(maxWidth: 740)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
