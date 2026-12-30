import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "uninstall-daemon.sh"

# Nachgebildete Befehle: Sie protokollieren ihre Argumente und ändern nichts am System.
FAKE_LAUNCHCTL = """#!/bin/sh
echo "launchctl $*" >> "$CALL_LOG"
case "$1" in
    bootout) : > "$CALL_LOG.booted-out" ;;
    print) if [ -z "$STUCK" ] && [ -f "$CALL_LOG.booted-out" ]; then exit 113; fi ;;
esac
exit 0
"""
FAKE_PMSET = """#!/bin/sh
echo "pmset $*" >> "$CALL_LOG"
[ -z "$PMSET_FAILS" ]
"""
FAKE_SLEEP = """#!/bin/sh
echo "sleep $*" >> "$CALL_LOG"
"""
FAKE_DAEMON = """#!/bin/sh
echo "batteryguardd $*" >> "$CALL_LOG"
for option in $FAIL; do
    if [ "$1" = "$option" ]; then echo "Fehlerdetail zu $1" >&2; exit 1; fi
done
# Wie das echte Binary: Eine gelungene Wiederherstellung löscht ihre Merkdatei.
if [ -z "$KEEP_STATE" ]; then
    case "$1" in
        --restore) rm -f "$STATE_DIR/powermode-before.json" "$STATE_DIR/sleep-disabled.marker" ;;
        --restore-system-limit) rm -f "$STATE_DIR/system-limit-original.json" ;;
    esac
fi
exit 0
"""
STATE_FILES = ("system-limit-original.json", "powermode-before.json", "sleep-disabled.marker")


def write_executable(path, body):
    path.write_text(body, encoding="utf-8")
    path.chmod(0o755)


class UninstallDaemonTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        fakes = root / "bin"
        fakes.mkdir()
        write_executable(fakes / "launchctl", FAKE_LAUNCHCTL)
        write_executable(fakes / "pmset", FAKE_PMSET)
        write_executable(fakes / "sleep", FAKE_SLEEP)

        self.binary = root / "batteryguardd"
        write_executable(self.binary, FAKE_DAEMON)
        self.target_dir = root / "Application Support"
        self.target_dir.mkdir()
        self.config = self.target_dir / "config.json"
        self.config.write_text("{}", encoding="utf-8")
        self.low_power_state = self.target_dir / "lowpowermode-before.txt"
        self.original_limit = self.target_dir / "system-limit-original.json"
        self.plist = root / "daemon.plist"
        self.plist.write_text("<plist/>", encoding="utf-8")
        self.log = root / "batteryguard.log"
        self.log.write_text("", encoding="utf-8")

        self.calls_path = root / "calls.log"
        self.script = root / "uninstall-daemon.sh"
        self.script.write_text(self.redirected_script({
            "TARGET_BINARY": self.binary, "TARGET_DIR": self.target_dir,
            "PLIST_PATH": self.plist, "LOG_PATH": self.log,
        }), encoding="utf-8")
        self.env = dict(os.environ, PATH=f"{fakes}{os.pathsep}{os.environ['PATH']}",
                        CALL_LOG=str(self.calls_path), STATE_DIR=str(self.target_dir),
                        STUCK="", FAIL="", PMSET_FAILS="", KEEP_STATE="")

    def redirected_script(self, paths):
        # Nur die Kopie wird umgebogen; das Skript selbst kennt keine Testschalter.
        lines = SCRIPT.read_text(encoding="utf-8").split("\n")
        for name, value in paths.items():
            matches = [i for i, line in enumerate(lines) if line.startswith(name + "=")]
            self.assertEqual(len(matches), 1, name)
            lines[matches[0]] = f'{name}="{value}"'
        text = "\n".join(lines)
        for old, new in (('"${EUID:-$(id -u)}"', '"0"'), ("/usr/bin/pmset", "pmset")):
            self.assertIn(old, text)
            text = text.replace(old, new)
        # Sicherung: Kein Test darf echte Systemdateien oder Systembefehle anfassen.
        for line in text.split("\n"):
            if not line.lstrip().startswith("#"):
                for real in ("/usr/local", "/Library/", "/var/log", "/usr/bin/", "/bin/launchctl"):
                    self.assertNotIn(real, line)
        return text

    def uninstall(self, *arguments, **env):
        return subprocess.run(["/bin/bash", str(self.script), *arguments], env={**self.env, **env},
                              capture_output=True, encoding="utf-8", timeout=60)

    def calls(self):
        return self.calls_path.read_text(encoding="utf-8").splitlines() if self.calls_path.exists() else []

    def pending_state(self):
        files = [self.target_dir / name for name in STATE_FILES]
        for file in files:
            file.write_text("80", encoding="utf-8")
        return files

    def test_stops_daemon_before_restoring(self):
        result = self.uninstall()
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        self.assertLess(calls.index("launchctl bootout system/com.batteryguard.daemon"),
                        calls.index("batteryguardd --restore"))

    def test_limit_restore_runs_with_saved_original(self):
        self.original_limit.write_text("80", encoding="utf-8")
        result = self.uninstall()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("batteryguardd --restore-system-limit", self.calls())

    def test_limit_restore_is_skipped_without_saved_original(self):
        # Ältere Dienste kennen die Option nicht und würden stattdessen als Dienst starten.
        result = self.uninstall()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("batteryguardd --restore-system-limit", self.calls())

    def test_success_without_purge_keeps_config(self):
        self.low_power_state.write_text("1", encoding="utf-8")
        result = self.uninstall()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("pmset -b lowpowermode 1", self.calls())
        self.assertFalse(self.low_power_state.exists())
        self.assertFalse(self.binary.exists())
        self.assertFalse(self.plist.exists())
        self.assertTrue(self.config.exists())

    def test_success_with_purge_removes_everything(self):
        result = self.uninstall("--purge")
        self.assertEqual(result.returncode, 0, result.stderr)
        for path in (self.binary, self.plist, self.target_dir, self.log):
            self.assertFalse(path.exists(), path)

    def test_failed_restore_keeps_binary_and_state(self):
        result = self.uninstall("--purge", FAIL="--restore")
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(self.binary.exists())
        self.assertTrue(self.config.exists())
        self.assertTrue(self.log.exists())
        self.assertFalse(self.plist.exists())
        self.assertIn("Fehlerdetail zu --restore", result.stderr)
        self.assertIn(f'sudo bash "{self.script}" --purge', result.stderr)

    def test_failed_limit_restore_keeps_binary(self):
        self.original_limit.write_text("80", encoding="utf-8")
        result = self.uninstall(FAIL="--restore-system-limit")
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(self.binary.exists())
        self.assertIn("Fehlerdetail zu --restore-system-limit", result.stderr)

    def test_failed_low_power_restore_keeps_state_file(self):
        self.low_power_state.write_text("0", encoding="utf-8")
        result = self.uninstall("--purge", PMSET_FAILS="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(self.low_power_state.exists())
        self.assertTrue(self.binary.exists())

    def test_stuck_daemon_changes_nothing(self):
        self.low_power_state.write_text("1", encoding="utf-8")
        result = self.uninstall("--purge", "--force", STUCK="1")
        self.assertNotEqual(result.returncode, 0)
        calls = self.calls()
        self.assertFalse([call for call in calls if call.startswith(("batteryguardd", "pmset"))])
        self.assertEqual(calls.count("sleep 1"), 30)
        for path in (self.binary, self.plist, self.config, self.log, self.low_power_state):
            self.assertTrue(path.exists(), path)
        self.assertIn("erneut", result.stderr)

    def test_force_removes_despite_failed_restore(self):
        self.original_limit.write_text("80", encoding="utf-8")
        result = self.uninstall("--purge", "--force", FAIL="--restore --restore-system-limit")
        self.assertEqual(result.returncode, 0, result.stderr)
        for path in (self.binary, self.plist, self.target_dir, self.log):
            self.assertFalse(path.exists(), path)
        self.assertIn("pmset -g", result.stderr)

    def test_force_without_purge_keeps_config(self):
        result = self.uninstall("--force", FAIL="--restore")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(self.binary.exists())
        self.assertTrue(self.config.exists())

    def test_missing_binary_with_pending_state_fails_and_keeps_state(self):
        # Etwa nach --force oder wenn der Dienst aus dem App-Bundle lief.
        self.binary.unlink()
        for name in STATE_FILES:
            with self.subTest(name=name):
                self.target_dir.mkdir(exist_ok=True)
                self.config.write_text("{}", encoding="utf-8")
                state = self.target_dir / name
                state.write_text("80", encoding="utf-8")
                result = self.uninstall("--purge")
                self.assertNotEqual(result.returncode, 0)
                self.assertTrue(state.exists())
                self.assertTrue(self.config.exists())
                self.assertIn(name, result.stderr)
                self.assertIn("neu installieren", result.stderr)
                self.assertIn("pmset -g", result.stderr)
                self.assertNotIn(f"{self.binary} und", result.stderr)
                state.unlink()

    def test_missing_binary_without_state_succeeds(self):
        self.binary.unlink()
        result = self.uninstall("--purge")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(self.plist.exists())
        self.assertFalse(self.target_dir.exists())

    def test_leftover_state_after_successful_calls_fails(self):
        # Zum Beispiel eine unlesbare Datei: Der Dienst meldet dann „nichts offen“.
        states = self.pending_state()
        result = self.uninstall("--purge", KEEP_STATE="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(self.binary.exists())
        for state in states:
            self.assertTrue(state.exists(), state)
            self.assertIn(state.name, result.stderr)

    def test_second_run_succeeds_once_restore_works(self):
        self.pending_state()
        first = self.uninstall("--purge", FAIL="--restore")
        self.assertNotEqual(first.returncode, 0)
        second = self.uninstall("--purge")
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertFalse(self.binary.exists())
        self.assertFalse(self.target_dir.exists())

    def test_purge_after_forced_uninstall_does_not_silently_succeed(self):
        state = self.target_dir / "powermode-before.json"
        state.write_text("{}", encoding="utf-8")
        self.assertEqual(self.uninstall("--force", FAIL="--restore").returncode, 0)
        self.assertFalse(self.binary.exists())

        result = self.uninstall("--purge")
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(state.exists())

        forced = self.uninstall("--purge", "--force")
        self.assertEqual(forced.returncode, 0, forced.stderr)
        self.assertFalse(self.target_dir.exists())
        self.assertIn("pmset -g", forced.stderr)
        self.assertNotIn("erfolgreich", forced.stdout)


if __name__ == "__main__":
    unittest.main()
