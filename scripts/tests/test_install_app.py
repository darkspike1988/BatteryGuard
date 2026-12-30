import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "install-app.sh"

# Nachgebildete Befehle: Sie protokollieren ihre Argumente. cp, mv und rm arbeiten echt (nur im
# Testordner) und scheitern auf Wunsch.
FAKES = {
    "codesign": '[ -z "$CODESIGN_FAILS" ]\n',
    "open": "", "pkill": "", "xattr": "", "chown": "", "lsregister": "",
    # Bei OSASCRIPT_HANGS wartet niemand die Automations-Abfrage ab; dann vergeht auch die Zeit wirklich.
    "osascript": '[ -z "$OSASCRIPT_HANGS" ] || { echo $$ > "$OSASCRIPT_HANGS"; exec /bin/sleep 30; }\n',
    "sleep": '[ -z "$OSASCRIPT_HANGS" ] || exec /bin/sleep "$@"\n',
    "PlistBuddy": "echo com.batteryguard.app\n",
    # Ohne Terminal bekommt sudo kein Passwort und scheitert.
    "sudo": '[ -n "$SUDO_WORKS" ] || exit 1\nexec "$@"\n',
    # Bei CP_FAILS bleibt wie nach voller Platte eine halbe Kopie liegen.
    "cp": 'if [ -n "$CP_FAILS" ]; then /bin/mkdir -p "$3/Contents"; exit 1; fi\nexec /bin/cp "$@"\n',
    # Beim Tausch lässt sich anhalten (PAUSE) und scheitern (SWAP_FAILS).
    "mv": """case "$1" in *.neu)
        if [ -n "$PAUSE" ]; then
            : > "$PAUSE.reached"
            tries=0
            while [ ! -f "$PAUSE.go" ] && [ "$tries" -lt 200 ]; do /bin/sleep 0.05; tries=$((tries + 1)); done
        fi
        [ -z "$SWAP_FAILS" ] || exit 1 ;;
esac
exec /bin/mv "$@"
""",
    "rm": 'case "$2" in *.alt) if [ -n "$OLD_STAYS" ] && [ -d "$2" ]; then exit 1; fi ;; esac\nexec /bin/rm "$@"\n',
}


def write_executable(path, body):
    path.write_text(body, encoding="utf-8")
    path.chmod(0o755)


def make_app(path, version):
    (path / "Contents").mkdir(parents=True)
    (path / "Contents" / "version").write_text(version, encoding="utf-8")


class InstallAppTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.fakes = self.root / "bin"
        self.fakes.mkdir()
        for name, body in FAKES.items():
            write_executable(self.fakes / name, f'#!/bin/sh\necho "{name} $*" >> "$CALL_LOG"\n{body}')

        self.apps = self.root / "Programme"
        self.apps.mkdir()
        self.app = self.apps / "B-Guard.app"
        self.new_app = self.apps / "B-Guard.app.neu"
        self.old_app = self.apps / "B-Guard.app.alt"
        self.legacy_app = self.apps / "BatteryGuard.app"
        self.source = self.root / "dist" / "B-Guard.app"
        make_app(self.source, "neu")

        self.calls_path = self.root / "calls.log"
        self.script = self.root / "scripts" / "install-app.sh"
        self.script.parent.mkdir()
        self.write_script(self.apps)
        self.env = dict(os.environ, PATH=f"{self.fakes}{os.pathsep}{os.environ['PATH']}",
                        CALL_LOG=str(self.calls_path), CODESIGN_FAILS="", CP_FAILS="", SWAP_FAILS="",
                        OLD_STAYS="", SUDO_WORKS="", PAUSE="", OSASCRIPT_HANGS="")

    def write_script(self, writable_check):
        # Nur die Kopie wird umgebogen; das Skript selbst kennt keine Testschalter.
        lines = SCRIPT.read_text(encoding="utf-8").split("\n")
        for name, value in {"APP_SRC": self.source, "APPS_DIR": writable_check, "DEST_APP": self.app,
                            "LEGACY_APP": self.legacy_app, "LSREGISTER": self.fakes / "lsregister"}.items():
            matches = [i for i, line in enumerate(lines) if line.lstrip().startswith(name + "=")]
            self.assertEqual(len(matches), 1, name)
            lines[matches[0]] = f'{name}="{value}"'
        text = "\n".join(lines).replace("/usr/libexec/PlistBuddy", "PlistBuddy")
        # Sicherung: Kein Test darf den echten Programme-Ordner oder echte Systembefehle anfassen.
        for line in text.split("\n"):
            if not line.lstrip().startswith("#"):
                for real in ("/Applications", "/System/", "/Library/", "/usr/", "/bin/rm", "/bin/mv"):
                    self.assertNotIn(real, line)
        self.script.write_text(text, encoding="utf-8")

    def install(self, **env):
        return subprocess.run(["/bin/bash", str(self.script)], env={**self.env, **env}, stdin=subprocess.DEVNULL,
                              capture_output=True, encoding="utf-8", timeout=60)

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

    def called(self, command):
        return [call for call in self.calls() if call.startswith(command + " ")]

    def version(self, app):
        return (app / "Contents" / "version").read_text(encoding="utf-8")

    def assert_only_app(self, version):
        self.assertEqual(self.version(self.app), version)
        self.assertEqual(sorted(path.name for path in self.apps.iterdir()), ["B-Guard.app"])
        self.assertEqual(sorted(path.name for path in self.app.iterdir()), ["Contents"])

    def assert_old_app_untouched(self, result):
        self.assertNotEqual(result.returncode, 0)
        self.assert_only_app("alt")
        # Die laufende App bleibt, solange es keine geprüfte neue gibt.
        for command in ("osascript", "pkill", "open"):
            self.assertEqual(self.called(command), [], command)

    def test_failed_copy_keeps_the_old_app(self):
        make_app(self.app, "alt")
        self.assert_old_app_untouched(self.install(CP_FAILS="1"))

    def test_failed_signature_check_keeps_the_old_app(self):
        make_app(self.app, "alt")
        self.assert_old_app_untouched(self.install(CODESIGN_FAILS="1"))

    def test_successful_update_replaces_the_app_and_leaves_no_leftovers(self):
        make_app(self.app, "alt")
        make_app(self.legacy_app, "uralt")
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_only_app("neu")
        calls = self.calls()
        verified = calls.index(f"codesign --verify --deep --strict {self.new_app}")
        self.assertLess(verified, calls.index("pkill -x BatteryGuard"))
        self.assertLess(calls.index("pkill -x BatteryGuard"), calls.index(f"open {self.app}"))
        self.assertEqual(self.called("sudo"), [])

    def test_hanging_quit_request_is_cut_off_without_leaving_a_process(self):
        make_app(self.app, "alt")
        pid_file = self.root / "osascript.pid"
        started = time.monotonic()
        result = self.install(OSASCRIPT_HANGS=str(pid_file))
        self.assertLess(time.monotonic() - started, 20)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_only_app("neu")
        self.assertEqual(self.called("pkill"), ["pkill -x BatteryGuard"])
        with self.assertRaises(ProcessLookupError):
            os.kill(int(pid_file.read_text()), 0)

    def test_first_install(self):
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_only_app("neu")

    def test_failed_swap_puts_the_old_app_back(self):
        make_app(self.app, "alt")
        result = self.install(SWAP_FAILS="1")
        self.assertNotEqual(result.returncode, 0)
        self.assert_only_app("alt")
        self.assertEqual(self.called("open"), [])

    def test_closed_output_still_puts_the_old_app_back(self):
        make_app(self.app, "alt")
        self.assertNotEqual(self.run_with_closed_output(["/bin/bash", str(self.script)], SWAP_FAILS="1"), 0)
        self.assert_only_app("alt")

    def test_stale_new_copy_is_removed_first(self):
        make_app(self.app, "alt")
        make_app(self.new_app, "halb")
        (self.new_app / "Rest").write_text("x", encoding="utf-8")
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_only_app("neu")

    def test_stale_old_copy_does_not_swallow_the_app(self):
        make_app(self.app, "alt")
        make_app(self.old_app, "uralt")
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_only_app("neu")

    def test_missing_app_is_put_back_from_the_old_copy(self):
        # Ein früherer Lauf wurde zwischen den beiden Umbenennungen beendet.
        make_app(self.old_app, "alt")
        make_app(self.new_app, "halb")
        result = self.install(CODESIGN_FAILS="1")
        self.assertNotEqual(result.returncode, 0)
        self.assert_only_app("alt")

    def test_old_copy_that_cannot_be_removed_does_not_undo_the_update(self):
        make_app(self.app, "alt")
        result = self.install(OLD_STAYS="1")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.version(self.app), "neu")
        self.assertEqual(self.version(self.old_app), "alt")
        self.assertIn(str(self.old_app), result.stderr)

    def test_without_write_access_the_update_runs_through_sudo(self):
        make_app(self.app, "alt")
        self.write_script(self.root / "nicht-beschreibbar")
        result = self.install(SUDO_WORKS="1")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_only_app("neu")
        self.assertIn(f"sudo mv {self.new_app} {self.app}", self.calls())

    def test_refused_sudo_keeps_the_old_app(self):
        make_app(self.app, "alt")
        self.write_script(self.root / "nicht-beschreibbar")
        self.assert_old_app_untouched(self.install())


if __name__ == "__main__":
    unittest.main()
