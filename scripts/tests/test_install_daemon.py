import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "install-daemon.sh"

# Nachgebildete Befehle: Sie protokollieren ihre Argumente und ändern nichts am System.
# launchctl merkt sich in $LOADED, welches Binary gerade als Dienst geladen ist. Mit SLOW_STOP bleibt
# ein beendeter Dienst noch so viele print-Aufrufe lang geladen; so lange scheitert bootstrap.
FAKES = {
    "launchctl": """case "$1" in
    print)
        if [ -f "$LOADED.stopping" ]; then
            left=$(cat "$LOADED.stopping")
            if [ "$left" -gt 0 ]; then echo $((left - 1)) > "$LOADED.stopping"; exit 0; fi
            rm -f "$LOADED.stopping"
        fi
        [ -f "$LOADED" ] || exit 113 ;;
    bootout)
        if [ -f "$LOADED" ] && [ -n "$SLOW_STOP" ]; then echo "$SLOW_STOP" > "$LOADED.stopping"; fi
        rm -f "$LOADED"
        if [ -n "$PAUSE" ]; then
            : > "$PAUSE.reached"
            tries=0
            while [ ! -f "$PAUSE.go" ] && [ "$tries" -lt 200 ]; do /bin/sleep 0.05; tries=$((tries + 1)); done
        fi ;;
    bootstrap)
        [ ! -f "$LOADED.stopping" ] || exit 37
        if [ "$(cat "$BINARY")" = new-binary ] && [ -n "$NEW_BOOTSTRAP_FAILS" ]; then exit 5; fi
        if [ "$(cat "$BINARY")" = old-binary ] && [ -n "$OLD_BOOTSTRAP_FAILS" ]; then exit 5; fi
        cat "$BINARY" > "$LOADED" ;;
    kickstart) [ -z "$KICKSTART_FAILS" ] || exit 1 ;;
esac
exit 0
""",
    "codesign": '[ -z "$CODESIGN_FAILS" ]\n',
    "plutil": '[ -z "$PLUTIL_FAILS" ]\n',
    "chown": "", "xattr": "", "sleep": "",
    "stat": 'case "$2" in %u) echo 0 ;; %Lp) echo 755 ;; esac\n',
    # Wie install(1), aber ohne Besitzerwechsel.
    "install": """while [ $# -gt 2 ]; do
    case "$1" in
        -o|-g) shift 2 ;;
        -m) mode="$2"; shift 2 ;;
    esac
done
cp "$1" "$2" && chmod "$mode" "$2"
""",
}
# Fehlerstellen nach dem Beenden des alten Dienstes: nach dem Ersetzen der Binary, beim Laden
# und beim Starten des neuen Dienstes.
FAILURES = ("PLUTIL_FAILS", "NEW_BOOTSTRAP_FAILS", "KICKSTART_FAILS")


def write_executable(path, body):
    path.write_text(body, encoding="utf-8")
    path.chmod(0o755)


class InstallDaemonTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = self.root = Path(temp.name)
        fakes = root / "bin"
        fakes.mkdir()
        for name, body in FAKES.items():
            write_executable(fakes / name, f'#!/bin/sh\necho "{name} $*" >> "$CALL_LOG"\n{body}')

        self.local = root / "local"
        self.binary = self.local / "libexec" / "batteryguardd"
        self.target_dir = root / "Application Support"
        self.plist = root / "LaunchDaemons" / "daemon.plist"
        self.stages = root / "stages"
        self.loaded = root / "loaded"
        self.source = root / "neu"
        self.source.write_text("new-binary\n", encoding="utf-8")

        self.calls_path = root / "calls.log"
        self.script = root / "install-daemon.sh"
        self.script.write_text(self.redirected_script({
            "TARGET_BINARY": self.binary, "TARGET_DIR": self.target_dir,
            "PLIST_PATH": self.plist, "LOG_PATH": root / "batteryguard.log",
        }), encoding="utf-8")
        self.env = dict(os.environ, PATH=f"{fakes}{os.pathsep}{os.environ['PATH']}",
                        CALL_LOG=str(self.calls_path), LOADED=str(self.loaded), BINARY=str(self.binary),
                        CODESIGN_FAILS="", PLUTIL_FAILS="", NEW_BOOTSTRAP_FAILS="", OLD_BOOTSTRAP_FAILS="",
                        KICKSTART_FAILS="", SLOW_STOP="", PAUSE="")
        self.reset()

    def redirected_script(self, paths):
        # Nur die Kopie wird umgebogen; das Skript selbst kennt keine Testschalter.
        lines = SCRIPT.read_text(encoding="utf-8").split("\n")
        for name, value in paths.items():
            matches = [i for i, line in enumerate(lines) if line.startswith(name + "=")]
            self.assertEqual(len(matches), 1, name)
            lines[matches[0]] = f'{name}="{value}"'
        text = "\n".join(lines)
        for old, new in (('"${EUID:-$(id -u)}"', '"0"'),
                         ('require_root_only_dir "/usr/local"', f'require_root_only_dir "{self.local}"'),
                         ("/private/var/tmp/", f"{self.stages}/")):
            self.assertIn(old, text)
            text = text.replace(old, new)
        # Sicherung: Kein Test darf echte Systemdateien oder Systembefehle anfassen.
        for line in text.split("\n"):
            if not line.lstrip().startswith("#"):
                for real in ("/usr/local", "/Library/", "/var/log", "/private/var/tmp", "/usr/bin/", "/bin/launchctl"):
                    self.assertNotIn(real, line)
        return text

    def reset(self, installed=True, loaded=True):
        for path in (self.local, self.target_dir, self.plist.parent, self.stages):
            shutil.rmtree(path, ignore_errors=True)
        for path in (self.binary.parent, self.plist.parent, self.stages):
            path.mkdir(parents=True)
        for path in (self.loaded, self.root / "loaded.stopping", self.calls_path):
            if path.exists():
                path.unlink()
        if installed:
            write_executable(self.binary, "old-binary\n")
            self.plist.write_text("old-plist\n", encoding="utf-8")
            if loaded:
                self.loaded.write_text("old-binary\n", encoding="utf-8")

    def install(self, **env):
        return subprocess.run(["/bin/bash", str(self.script), str(self.source)], env={**self.env, **env},
                              stdin=subprocess.DEVNULL, capture_output=True, encoding="utf-8", timeout=60)

    def run_with_closed_output(self, command, **env):
        # Wer die Ausgabe liest, verschwindet an der Haltestelle: Die nächste Meldung löst SIGPIPE aus.
        pause = self.root / "pause"
        process = subprocess.Popen(command, env={**self.env, **env, "PAUSE": str(pause)},
                                   stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.addCleanup(process.kill)
        deadline = time.monotonic() + 30
        while not pause.with_suffix(".reached").exists():
            self.assertLess(time.monotonic(), deadline, "Haltestelle nicht erreicht")
            time.sleep(0.01)
        process.stdout.close()
        process.stderr.close()
        pause.with_suffix(".go").touch()
        return process.wait(timeout=60)

    def calls(self):
        return self.calls_path.read_text(encoding="utf-8").splitlines() if self.calls_path.exists() else []

    def read(self, path):
        return path.read_text(encoding="utf-8") if path.exists() else None

    def assert_no_leftovers(self):
        self.assertEqual([path.name for path in self.binary.parent.iterdir()], [self.binary.name])
        self.assertEqual([path.name for path in self.plist.parent.iterdir()], [self.plist.name])
        self.assertEqual(list(self.stages.iterdir()), [])
        if self.target_dir.exists():
            self.assertEqual([path.name for path in self.target_dir.iterdir()], ["config.json"])

    def assert_old_files(self):
        self.assertEqual(self.read(self.binary), "old-binary\n")
        self.assertEqual(self.read(self.plist), "old-plist\n")
        self.assertTrue(os.access(self.binary, os.X_OK))
        self.assert_no_leftovers()

    def test_success(self):
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.read(self.binary), "new-binary\n")
        self.assertIn("com.batteryguard.daemon", self.read(self.plist))
        self.assertEqual(self.read(self.loaded), "new-binary\n")
        self.assertIn("launchctl kickstart -k system/com.batteryguard.daemon", self.calls())
        self.assertNotIn("bisherige", result.stderr)
        self.assert_no_leftovers()

    def test_failure_after_bootout_restores_and_restarts_the_old_daemon(self):
        for failure in FAILURES:
            with self.subTest(failure=failure):
                self.reset()
                result = self.install(**{failure: "1"})
                self.assertNotEqual(result.returncode, 0)
                self.assert_old_files()
                self.assertEqual(self.read(self.loaded), "old-binary\n")
                self.assertIn("Der bisherige Dienst läuft wieder.", result.stderr)

    def test_no_restart_if_it_was_not_loaded(self):
        for failure in FAILURES:
            with self.subTest(failure=failure):
                self.reset(loaded=False)
                result = self.install(**{failure: "1"})
                self.assertNotEqual(result.returncode, 0)
                self.assert_old_files()
                self.assertFalse(self.loaded.exists())
                self.assertNotIn("läuft wieder", result.stderr)

    def test_old_daemon_that_cannot_be_restarted_is_reported(self):
        result = self.install(NEW_BOOTSTRAP_FAILS="1", OLD_BOOTSTRAP_FAILS="1")
        self.assertNotEqual(result.returncode, 0)
        self.assert_old_files()
        self.assertIn("konnte nicht gestartet werden", result.stderr)

    def test_failure_before_bootout_leaves_the_daemon_alone(self):
        result = self.install(CODESIGN_FAILS="1")
        self.assertNotEqual(result.returncode, 0)
        self.assert_old_files()
        self.assertEqual(self.read(self.loaded), "old-binary\n")
        self.assertFalse([call for call in self.calls() if call.startswith("launchctl")])

    def test_failed_first_install_keeps_the_new_files(self):
        self.reset(installed=False)
        result = self.install(NEW_BOOTSTRAP_FAILS="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.read(self.binary), "new-binary\n")
        self.assertTrue(self.plist.exists())
        self.assertIn("bleiben für einen erneuten Start erhalten", result.stderr)
        self.assertNotIn("bisherige", result.stderr)

    def test_closed_output_after_bootout_still_restores_the_old_daemon(self):
        status = self.run_with_closed_output(["/bin/bash", str(self.script), str(self.source)])
        self.assertNotEqual(status, 0)
        self.assertEqual(self.read(self.loaded), "old-binary\n")
        self.assert_old_files()

    def test_waits_for_a_slow_stop_before_replacing_files(self):
        result = self.install(SLOW_STOP="8")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.read(self.loaded), "new-binary\n")
        calls = self.calls()
        replaced = next(i for i, call in enumerate(calls) if call.startswith("install "))
        self.assertEqual(calls[:replaced].count("sleep 1"), 8)
        self.assert_no_leftovers()

    def test_daemon_that_stops_too_late_is_not_replaced_and_runs_again(self):
        result = self.install(SLOW_STOP="35")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("läuft nach 30 Sekunden noch", result.stderr)
        self.assertEqual(self.read(self.loaded), "old-binary\n")
        self.assert_old_files()
        # Zurückgelegt wird nur die Sicherung; die neue Binary kam nie an ihren Platz.
        sources = [call.split()[-2] for call in self.calls() if call.startswith("install ")]
        self.assertFalse([source for source in sources if source.endswith("/batteryguardd")])

    def test_waits_again_before_restarting_the_old_daemon(self):
        result = self.install(SLOW_STOP="8", KICKSTART_FAILS="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.read(self.loaded), "old-binary\n")
        self.assert_old_files()
        self.assertIn("Der bisherige Dienst läuft wieder.", result.stderr)


if __name__ == "__main__":
    unittest.main()
