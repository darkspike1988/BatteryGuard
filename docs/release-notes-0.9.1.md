# B-Guard 0.9.1

Veröffentlicht am 30. Dezember 2026. Enthält auch 0.6.0 bis 0.9.0, die nicht einzeln erschienen sind.

0.9.1 führt zuverlässig in den Normalbetrieb zurück, behebt Fehler bei Schlaf und Temperatur, verbraucht weniger und macht das Aktualisieren sicherer. App und Hintergrunddienst haben Version 0.9.1.

## Vor dem Aktualisieren

- **Der Hintergrunddienst 0.9.1 ist erforderlich.** Nach dem Ersetzen der App den Dienst in den Einstellungen mit „Dienst aktualisieren“ erneuern. Bis dahin gibt die App Ladeaktionen und „Alles auf Normalbetrieb“ nicht frei; der alte Dienst arbeitet mit den gespeicherten Einstellungen weiter. Konfiguration und Verlauf bleiben erhalten.
- **Der verschlüsselte Verlauf hat ein neues Format.** Versionen bis 0.9.0 halten die Datei für beschädigt, verschieben sie nach `history-recovery-*` und beginnen mit einem leeren Verlauf. Wer zu einer älteren Version zurück will, schaltet vorher die Verschlüsselung aus und wartet die nächste Messung ab.
- **Manches erscheint zum ersten Mal und ist noch nicht am Gerät abgenommen.** Die App liest jetzt alle Statusfelder des Dienstes. Dadurch werden sichtbar:
  - die Auswahl „macOS-Limit“,
  - „Einmal entladen · experimentell“,
  - die Sperre durch IT-Vorgaben (der Dienst hat sie schon bisher durchgesetzt),
  - Hinweise zu Apples Akku-Kalibrierung und zu geänderten Fähigkeiten,
  - außerdem die Einstellung für den High Power Mode (auf Macs, die ihn anbieten), die SoC-Leistung und die Fähigkeiten in der Diagnose.

## Sauberer Rückbau

- „Schutz aus“ gibt im macOS-Limit-Modus dein eigenes Ladelimit zurück, statt 100 % zu setzen, auch während eines Vollladens.
- Das Entfernen des Dienstes beendet ihn zuerst und stellt dann den Normalzustand wieder her. Scheitert das, bleiben Dienstprogramm und Merkdateien für einen neuen Versuch erhalten. Im Terminal erzwingt `--force` das Entfernen trotzdem.

## Normalbetrieb und Absicherung

- **Alles auf Normalbetrieb:** Ein Knopf in den Einstellungen schaltet den Schutz aus, hebt Sonderaktionen und Energiesparregeln auf und deaktiviert alle Zeitpläne, ohne sie zu löschen. Erfolg meldet die App erst, wenn der Dienst bestätigt, dass alles zurückgegeben ist.
- **Andere Ladeprogramme:** Die App warnt, wenn AlDente, BatFi oder batt ebenfalls das Laden steuern.
- **Hängender Dienst:** Kommt die Regelschleife fünf Minuten lang nicht voran (Schlafzeit zählt nicht), gibt der Dienst Netzteil, Laden, MagSafe-LED und Schlafsperre frei und startet neu.

## Schlaf und Temperatur

- Im macOS-Limit-Modus hebt der Schlaf das Limit nie über das Ziel und nie über den Wert, der im Wachzustand galt.
- Zu heiß oder zu kalt bleibt das Laden im Schlaf auch unter der unteren Grenze gesperrt, außer der Akku ist fast leer. Das setzt eine separate Ladesperre voraus.
- Ein zum Entladen getrenntes Netzteil führt nicht mehr dazu, dass im Schlaf geladen wird. Ein vom Temperaturschutz getrenntes Netzteil wird vor dem Schlaf wieder verbunden.
- Nach dem Aufwachen wird zwischen den Grenzen weitergeladen, wenn vorher geladen wurde. Bei externem Monitor gilt das Monitorprofil auch im Schlaf.
- Im macOS-Limit-Modus hält der Temperaturschutz das Laden auch dann an, wenn er am Akku oder am externen Monitor begonnen hat. Top Up und Halten laden keinen zu kalten Akku, und nach einer Kältepause wird weitergeladen.
- Ohne separate Ladesperre sagt die App, dass Hitze- und Kälteschutz im Automatikmodus nicht greifen.

## Weniger Verbrauch

- Der verschlüsselte Verlauf wird nur noch ergänzt statt jede Minute neu geschrieben.
- Die SoC-Leistung wird nur gemessen, solange sie jemand ansieht. Die Prozessliste der Diagnose läuft nur bei sichtbarem Fenster.

## Behobene Fehler

- Die Lebensdauer-Analyse zeigte die Kapazitätsquote hundertfach.
- Ein scheiternder neuerer Zeitplan verdrängt keinen älteren gültigen mehr. „Halten“ und „Einmalentladung“ lassen sich für Zeitpläne nicht mehr neu wählen.
- Fehlermeldungen einer Aktion bleiben 30 Sekunden sichtbar, statt sofort zu verschwinden.
- Auffälligkeiten werden auch im Hintergrund mit frischen Messwerten geprüft; „Netzteil liefert keinen Strom“ erst nach zwei Messungen in Folge.
- Ein beschädigter Verlauf wird vor dem Kürzen gesichert. Ist die Verschlüsselung an, aber kein Schlüssel zu bekommen, schreibt die App jetzt nichts, statt Klartext zu speichern.

## Sicheres Aktualisieren

- Bricht die Installation des Dienstes ab, legt der Installer den bisherigen Dienst zurück und startet ihn wieder, falls er vorher geladen war.
- `scripts/install-app.sh` ersetzt die App erst, wenn die neue Kopie geprüft ist. Scheitert etwas, bleibt die bisherige erhalten.

## Prüfstand

475 Tests in 57 Suiten (Swift Testing) und 47 Skripttests bestanden. Das ersetzt keine Abnahme am Gerät. Offen sind: Ruhezustand über Nacht, Wärme mit Abziehen und Anstecken, Deckel zu am Monitor, Deinstallation und Neuinstallation, „Alles auf Normalbetrieb“ und ein abgebrochenes Update.
