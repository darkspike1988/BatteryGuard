#!/usr/bin/env bash
set -euo pipefail

# scripts/uninstall-daemon.sh
# Beendet und deinstalliert den Root-LaunchDaemon 'batteryguardd'.
# Erst den Dienst beenden, dann den normalen Lade- und Adapterzustand wiederherstellen (--restore).
# Scheitert das, bleiben Binary und Zustandsdateien für einen neuen Versuch erhalten.
# Muss mit Administrator-/Root-Rechten (z. B. via 'sudo') ausgeführt werden.

TARGET_BINARY="/usr/local/libexec/batteryguardd"
TARGET_DIR="/Library/Application Support/BatteryGuard"
PLIST_PATH="/Library/LaunchDaemons/com.batteryguard.daemon.plist"
SERVICE_LABEL="com.batteryguard.daemon"
LOG_PATH="/var/log/batteryguard.log"

PURGE=false
FORCE=false
for arg in "$@"; do
    case "$arg" in
        --purge)
            PURGE=true
            ;;
        --force)
            FORCE=true
            ;;
        -h|--help)
            echo "Verwendung: sudo $0 [--purge] [--force]"
            echo "  --purge    Entfernt zusätzlich das Konfigurationsverzeichnis und Logdateien"
            echo "  --force    Deinstalliert auch dann, wenn die Wiederherstellung scheitert"
            exit 0
            ;;
        *)
            echo "Unbekannter Parameter: $arg" >&2
            echo "Verwendung: sudo $0 [--purge] [--force]" >&2
            exit 1
            ;;
    esac
done

# 1. Root-Prüfung
if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    echo "Fehler: Dieses Skript muss mit Root-Rechten ausgeführt werden (z. B. via 'sudo $0')." >&2
    exit 1
fi

echo "==> BatteryGuard Daemon-Deinstallation gestartet..."

# 2. LaunchDaemon beenden und warten, bis launchd ihn entladen hat
echo "--> Beende und entlade LaunchDaemon $SERVICE_LABEL..."
launchctl bootout "system/${SERVICE_LABEL}" 2>/dev/null || launchctl bootout system "$PLIST_PATH" 2>/dev/null || true
# Ein noch laufender Dienst würde die Wiederherstellung überschreiben. launchd gibt ihm
# standardmäßig 20 Sekunden zum Beenden.
WAITED=0
while launchctl print "system/${SERVICE_LABEL}" >/dev/null 2>&1; do
    if (( WAITED >= 30 )); then
        echo "Fehler: Der Dienst $SERVICE_LABEL läuft nach 30 Sekunden noch. Es wurde nichts entfernt." >&2
        echo "Er beendet sich möglicherweise noch; die Deinstallation kann gefahrlos erneut ausgeführt werden." >&2
        exit 1
    fi
    sleep 1
    WAITED=$((WAITED + 1))
done
if [[ -S "$TARGET_DIR/config.sock" ]]; then rm -f "$TARGET_DIR/config.sock"; fi

# 3. Failsafe: Normalen Lade- und Adapterzustand wiederherstellen
RESTORED=true
if [[ -x "$TARGET_BINARY" ]]; then
    echo "--> Rufe $TARGET_BINARY --restore auf (Failsafe: Ladekontrolle zurücksetzen)..."
    if ! "$TARGET_BINARY" --restore; then
        echo "Fehler: '$TARGET_BINARY --restore' ist fehlgeschlagen." >&2
        RESTORED=false
    fi
    # Ohne Merkdatei hat B-Guard das Limit nicht geändert. Ältere Dienste kennen die Option
    # zudem nicht und würden stattdessen als Dienst starten.
    if [[ -f "$TARGET_DIR/system-limit-original.json" ]] && ! "$TARGET_BINARY" --restore-system-limit; then
        echo "Fehler: Apples ursprüngliches Ladelimit konnte nicht zurückgesetzt werden." >&2
        RESTORED=false
    fi
else
    echo "--> Hinweis: $TARGET_BINARY existiert nicht oder ist nicht ausführbar. Überspringe --restore."
fi

# Eine noch vorhandene Merkdatei heißt: Diese Änderung ist nicht zurückgenommen, auch wenn kein
# Aufruf gescheitert ist (Binary fehlt, Datei unlesbar). --purge löschte sonst die alten Werte.
check_open() {
    if [[ -e "$TARGET_DIR/$1" ]]; then
        echo "Fehler: Noch nicht zurückgesetzt: $2 (Merkdatei $TARGET_DIR/$1)." >&2
        RESTORED=false
    fi
}
check_open system-limit-original.json "macOS-Ladelimit"
check_open powermode-before.json "Energiemodus"
check_open sleep-disabled.marker "Schlafsperre, von Hand: sudo pmset -a disablesleep 0"

# Von B-Guard geänderten Low Power Mode für Akkubetrieb auf den vorherigen Wert zurücksetzen.
LPM_STATE="$TARGET_DIR/lowpowermode-before.txt"
if [[ -f "$LPM_STATE" && ! -L "$LPM_STATE" ]]; then
    PREVIOUS_LPM="$(tr -cd '01' < "$LPM_STATE" | head -c 1)"
    if [[ "$PREVIOUS_LPM" == "0" || "$PREVIOUS_LPM" == "1" ]]; then
        echo "--> Setze Low Power Mode auf Akkubetrieb auf den vorherigen Wert ($PREVIOUS_LPM) zurück..."
        if /usr/bin/pmset -b lowpowermode "$PREVIOUS_LPM"; then
            rm -f "$LPM_STATE"
        else
            echo "Fehler: Low Power Mode konnte nicht zurückgesetzt werden." >&2
            RESTORED=false
        fi
    fi
fi

# 4. LaunchDaemon-Plist entfernen
if [[ -f "$PLIST_PATH" ]]; then
    echo "--> Entferne $PLIST_PATH..."
    rm -f "$PLIST_PATH"
else
    echo "--> Hinweis: Plist $PLIST_PATH nicht vorhanden."
fi

# 5. Bei Fehlern Binary und Zustandsdateien für einen neuen Versuch behalten (auch bei --purge)
if [[ "$RESTORED" != true && "$FORCE" != true ]]; then
    RETRY="sudo bash \"$0\""
    if [[ "$PURGE" = true ]]; then RETRY="$RETRY --purge"; fi
    echo "Fehler: Der Normalbetrieb ist nicht vollständig wiederhergestellt." >&2
    if [[ -x "$TARGET_BINARY" ]]; then
        echo "$TARGET_BINARY und '$TARGET_DIR' bleiben erhalten." >&2
        echo "Bitte die Deinstallation erneut ausführen, z. B. im Terminal: $RETRY" >&2
    else
        echo "'$TARGET_DIR' bleibt erhalten. Das Daemon-Binary $TARGET_BINARY fehlt oder ist nicht ausführbar." >&2
        echo "Bitte den Dienst neu installieren und die Deinstallation wiederholen ($RETRY)" >&2
        echo "oder von Hand prüfen: Systemeinstellungen → Batterie (Ladelimit, Energiemodus) und 'pmset -g'." >&2
    fi
    echo "Schlägt das dauerhaft fehl, lässt sich trotzdem deinstallieren mit: $RETRY --force" >&2
    exit 1
fi

# 6. Daemon-Binary entfernen
if [[ -f "$TARGET_BINARY" ]]; then
    echo "--> Entferne $TARGET_BINARY..."
    rm -f "$TARGET_BINARY"
else
    echo "--> Hinweis: Binary $TARGET_BINARY nicht vorhanden."
fi

# 7. Optionale Bereinigung (--purge)
if [[ "$PURGE" = true ]]; then
    echo "--> Bereinige Konfigurations- und Logdateien (--purge)..."
    rm -rf "$TARGET_DIR"
    rm -f "$LOG_PATH"
    echo "--> $TARGET_DIR und $LOG_PATH wurden gelöscht."
else
    if [[ -d "$TARGET_DIR" ]]; then
        echo "--> Hinweis: Konfigurationsdateien in '$TARGET_DIR' wurden beibehalten."
        echo "    Um diese ebenfalls zu löschen, führe '$0 --purge' aus."
    fi
fi

if [[ "$RESTORED" = true ]]; then
    echo "==> Deinstallation erfolgreich abgeschlossen!"
else
    echo "==> Deinstallation mit --force abgeschlossen."
    echo "Warnung: Der Normalbetrieb ist nicht vollständig wiederhergestellt. Bitte von Hand prüfen:" >&2
    echo "  Systemeinstellungen → Batterie (Ladelimit, Energiemodus) und 'pmset -g'." >&2
fi
