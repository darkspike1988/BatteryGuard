#!/usr/bin/env bash
set -euo pipefail

# scripts/install-app.sh
# Installiert die gebaute B-Guard.app für den aktuellen Benutzer:
# 1. Kopiert dist/B-Guard.app neben die installierte App (B-Guard.app.neu) und prüft die Signatur
# 2. Beendet erst danach eventuell laufende Instanzen
# 3. Tauscht die Apps aus; die bisherige bleibt bis zum Schluss als B-Guard.app.alt erhalten
# 4. Entfernt Quarantäne-Attribute (xattr)
# 5. Registriert die App bei LaunchServices (automatische Anzeige im Launchpad)
# 6. Startet die App
# Scheitert etwas, bleibt die bisherige App erhalten oder wird zurückgelegt.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_SRC="$PROJECT_DIR/dist/B-Guard.app"
APPS_DIR="/Applications"
DEST_APP="$APPS_DIR/B-Guard.app"
LEGACY_APP="$APPS_DIR/BatteryGuard.app"
NEW_APP="$DEST_APP.neu"
OLD_APP="$DEST_APP.alt"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

echo "==> Installation von B-Guard.app gestartet..."

# 1. Sicherstellen, dass die App gebaut wurde
if [[ ! -d "$APP_SRC" ]]; then
    echo "--> $APP_SRC nicht gefunden. Baue Release-App..."
    "$SCRIPT_DIR/build-app.sh"
fi

NEEDS_SUDO=false
if [[ ! -w "$APPS_DIR" ]]; then
    NEEDS_SUDO=true
    echo "Hinweis: Schreibrechte für $APPS_DIR erforderlich. Bitte Passwort eingeben:"
fi
as_needed() {
    if [[ "$NEEDS_SUDO" == true ]]; then sudo "$@"; else "$@"; fi
}

QUIT_PID=""
# Fehlt die App, kommt die bisherige zurück. Eine unfertige neue Kopie wird entfernt.
cleanup() {
    # Ohne Leser der Ausgabe darf keine Meldung die Wiederherstellung abbrechen.
    trap '' HUP INT TERM PIPE
    set +e
    if [[ -n "$QUIT_PID" ]]; then kill -KILL "$QUIT_PID" 2>/dev/null; fi
    if [[ ! -d "$DEST_APP" && -d "$OLD_APP" ]]; then
        echo "--> Stelle die bisherige App wieder her..." >&2
        as_needed mv "$OLD_APP" "$DEST_APP" || echo "Fehler: Die bisherige App liegt noch unter $OLD_APP." >&2
    fi
    if [[ -e "$NEW_APP" ]]; then as_needed rm -rf "$NEW_APP"; fi
}
trap cleanup EXIT

# Reste eines abgebrochenen Laufs
if [[ ! -d "$DEST_APP" && -d "$OLD_APP" ]]; then
    echo "--> Stelle die App aus einem abgebrochenen Lauf wieder her..."
    as_needed mv "$OLD_APP" "$DEST_APP"
fi
if [[ -e "$NEW_APP" ]]; then as_needed rm -rf "$NEW_APP"; fi

# 2. Neben die installierte App kopieren und prüfen, solange diese unberührt ist
echo "--> Kopiere App nach $NEW_APP..."
as_needed cp -R "$APP_SRC" "$NEW_APP"
if [[ "$NEEDS_SUDO" == true ]]; then
    sudo chown -R "$(id -un):admin" "$NEW_APP" 2>/dev/null || true
fi
echo "--> Prüfe die Signatur der neuen App..."
if ! codesign --verify --deep --strict "$NEW_APP"; then
    echo "Fehler: Die Signatur der neuen App ist ungültig. Die bisherige App bleibt unverändert." >&2
    exit 1
fi
# mv würde in einen liegengebliebenen Ordner hineinschieben, statt umzubenennen.
if [[ -e "$OLD_APP" ]]; then as_needed rm -rf "$OLD_APP"; fi

# 3. Laufende Instanz beenden falls aktiv
echo "--> Beende eventuell laufende B-Guard-Instanzen..."
# Die Automations-Abfrage kann niemand beantworten (etwa per SSH): nach 5 s abbrechen, pkill übernimmt.
osascript -e 'tell application id "com.batteryguard.app" to quit' >/dev/null 2>&1 &
QUIT_PID=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
    kill -0 "$QUIT_PID" 2>/dev/null || break
    sleep 0.5
done
kill -KILL "$QUIT_PID" 2>/dev/null || true
wait "$QUIT_PID" 2>/dev/null || true
QUIT_PID=""
pkill -x "BatteryGuard" 2>/dev/null || true
sleep 0.5

echo "--> Ersetze $DEST_APP..."
if [[ -e "$DEST_APP" ]]; then as_needed mv "$DEST_APP" "$OLD_APP"; fi
as_needed mv "$NEW_APP" "$DEST_APP"
if [[ -e "$OLD_APP" ]] && ! as_needed rm -rf "$OLD_APP"; then
    echo "Hinweis: Die bisherige App unter $OLD_APP konnte nicht gelöscht werden. Bitte von Hand entfernen." >&2
fi

# 4. Quarantäne-Attribute entfernen
echo "--> Entferne Quarantäne-Attribute..."
xattr -r -d com.apple.quarantine "$DEST_APP" 2>/dev/null || true

# 5. Bei LaunchServices registrieren (Launchpad / Finder Aktualisierung)
if [[ -x "$LSREGISTER" ]]; then
    echo "--> Registriere App bei LaunchServices..."
    "$LSREGISTER" -f "$DEST_APP"
fi

# Remove the legacy bundle only if it is this application's previous installation.
if [[ -d "$LEGACY_APP" ]] && [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$LEGACY_APP/Contents/Info.plist" 2>/dev/null || true)" == "com.batteryguard.app" ]]; then
    rm -rf "$LEGACY_APP"
fi

# 6. App starten
echo "--> Starte B-Guard..."
open "$DEST_APP"

echo "==> B-Guard erfolgreich installiert und gestartet!"
echo "    Programm-Pfad: $DEST_APP"
echo "    Launchpad:     App ist nun im Launchpad und in $APPS_DIR verfügbar"

echo "    Hintergrund:   Den Root-Daemon installierst du über das Menü oder mit: sudo ./scripts/install-daemon.sh"
