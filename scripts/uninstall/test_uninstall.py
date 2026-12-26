"""Test the standalone script against a private filesystem and fake macOS services."""
from pathlib import Path
import json
import os
import plistlib
import subprocess
import tempfile
import unittest

SOURCE = Path(__file__).with_name("Uninstall-Siloquy.sh").read_text()
DOMAIN = "org.example.siloquy.fixture"

# All side effects are replaced in a temporary copy. No test switches, command
# overrides or alternate roots are accepted by the distributed script itself.
STUBS = r'''
record() { echo "$*" >> "$HOME/events"; }
bounded() { shift; "$@"; }
account_home() { echo "$HOME"; }
sleep() { :; }
login_item() {
    if [[ "$1" == remove ]]; then
        record legacy
        if [[ -e "$HOME/login" ]]; then
            mv "$HOME/login" "$HOME/removed"
            echo matched
            return
        fi
    fi
    echo "$LOGIN_RESULT"
}
unregister_login() {
    record native
    if [[ -e "$HOME/login-invalid" ]]; then return 77; fi
    if [[ -e "$HOME/login-delayed" && ! -e "$HOME/removed" ]]; then return 1; fi
    [[ ! -e "$HOME/login-denied" ]]
}
pgrep() {
    if [[ "$4" == Dock ]]; then
        echo '102 103 104'
        return
    fi
    [[ -f "$HOME/live" ]] || return 1
    echo '100 101'
}
ps() {
    case "$3" in
        102) echo "  $EUID /System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"; return ;;
        103) echo "  $EUID /Applications/Unrelated.app/Contents/MacOS/Dock"; return ;;
        104) echo "  0 /System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"; return ;;
    esac
    if [[ "$3" == 100 ]]; then
        echo "  $EUID $RUNNING_APP/Contents/MacOS/Siloquy"
    else
        echo "  $EUID $HOME/Applications/Siloquy Dev.app/Contents/MacOS/Siloquy"
    fi
}
ask_quit() {
    record quit
    if [[ "$STOP" == quit ]]; then mv "$HOME/live" "$HOME/done"; fi
}
kill() {
    if [[ "$1" == -0 ]]; then return 1; fi
    record "$1" "$2"
    if [[ "$2" == 102 ]]; then [[ "$DOCK" != refresh_failure ]]; return; fi
    if [[ "$1" == "-$STOP" ]]; then mv "$HOME/live" "$HOME/done"; fi
}
hdiutil() {
    case "$1" in
        info) cat "$HOME/images" ;;
        detach)
            record detach "$2" "${4-}"
            [[ "$EJECT" != denied ]] || return 1
            [[ "$EJECT" != busy || "${4-}" == -force ]] || return 1
            mv "$2" "$2.ejected"
            ;;
    esac
}
reset_privacy() { record privacy; [[ ! -e "$HOME/no-reset" ]]; }
dock_entries() {
    [[ "$DOCK" != unreadable ]] || return 1
    if [[ ! -f "$HOME/tile" ]]; then echo 0; return; fi
    if [[ "$1" == clear ]]; then
        record dock
        if [[ "$DOCK" != retained ]]; then mv "$HOME/tile" "$HOME/tile.removed"; fi
    fi
    echo 1
}
native_preferences() {
    local file="$HOME/$1"
    if [[ "$1" == standard && "$2" == check && -f "$HOME/recreate.later" ]]; then
        cp "$HOME/Trash/Library/Preferences/$id.plist" "$lib/Preferences/$id.plist"
        mv "$HOME/recreate.later" "$HOME/recreated"
    fi
    if [[ "$1" == standard && "$PREFS" == unreadable ]]; then return 124; fi
    if [[ "$1" == standard && "$PREFS" == settling && "$2" == check ]]; then
        record read
        if [[ -f "$file.settling" ]]; then mv "$file.settling" "$file.deleted"; echo 76; return; fi
    fi
    if [[ "$PREFS" == late && "$2" == check && -f "$file.pending" ]]; then
        mv "$file.pending" "$file"
        echo 0
        return
    fi
    if [[ ! -f "$file" ]]; then echo 0; return; fi
    if [[ "$2" == clear ]]; then
        record preferences
        case "$PREFS" in
            stale) touch "$file.stale" ;;
            blocked|fallback) return 1 ;;
            late) mv "$file" "$file.pending" ;;
            retained|replace|settling) echo 76; return ;;
            *) mv "$file" "$file.deleted" ;;
        esac
    elif [[ -e "$file.stale" ]]; then
        mv "$file" "$file.deleted"
    fi
    if [[ "$PREFS" == retained || "$PREFS" == replace ]]; then echo 76; else echo 1; fi
}
defaults() {
    local file="$HOME/standard"
    if [[ "$1" == -currentHost ]]; then file="$HOME/host"; shift; fi
    if [[ "$1" == export && "$2" == "$id" && "$3" == "-" && "$file" == "$HOME/standard" ]]; then
        record refresh
        echo "private_export_data"
        if [[ -f "$HOME/refreshable" && ! -e "$lib/Preferences/$id.plist" ]]; then
            mv "$file" "$file.deleted"
        fi
        return 0
    fi
    if [[ "$1" == write && "$2" == "$id" && "$3" == '{}' && "$file" == "$HOME/standard" ]]; then
        record replace
        if [[ "$PREFS" == settling ]]; then mv "$file" "$file.settling"; return; fi
        if [[ "$PREFS" == retained ]]; then
            if [[ -e "$HOME/relaunch" ]]; then touch "$HOME/live"; fi
            return 0
        fi
        [[ "$PREFS" == replace ]] || return 1
        mv "$file" "$file.deleted"
        return
    fi
    [[ "$1" == delete && "$2" == "$id" ]] || return 32
    record fallback "$file"
    if [[ "$PREFS" == retained || "$PREFS" == replace || "$PREFS" == settling ]]; then return 0; fi
    [[ "$PREFS" != blocked && "$PREFS" != unreadable ]] || return 1
    mv "$file" "$file.deleted"
}
fake_trash() {
    local dest="$HOME/Trash/${1#"$HOME/"}"
    [[ "$1" == "$HOME/"* ]] || exit 61
    record trash "$1"
    if [[ "$DENIED" == "$1" ]]; then return 0; fi
    mkdir -p "${dest%/*}"
    mv "$1" "$dest"
    if [[ "$1" == "$lib/Preferences/$id.plist" ]]; then
        if [[ -e "$HOME/delayed" ]]; then
            mv "$HOME/delayed" "$HOME/recreate.later"
        elif [[ -e "$HOME/recreate" ]]; then
            cp "$dest" "$1"
        elif [[ "$PREFS" == retained && ! -e "$HOME/cached" && ! -e "$HOME/refreshable" ]]; then
            mv "$HOME/standard" "$HOME/standard.deleted"
        fi
    fi
}
'''


def temporary_script(home):
    source = SOURCE.replace("com.victorrodrigues.siloquy", DOMAIN)
    source = source.replace('"/Applications/Siloquy.app"', '"$HOME/System Applications/Siloquy.app"')
    source = source.replace(r"^\/Volumes\/", "^" + str(home / "Volumes").replace("/", r"\/") + r"\/")
    start = source.index("  if [[ -x /usr/bin/trash")
    end = source.index('  if exists "$path"; then', start)
    source = source[:start] + '  fake_trash "$path"\n' + source[end:]
    source = source.replace("# Entry point.", STUBS + "\n# Entry point.")
    # Remove the implementations that touch real account state even though
    # the mock functions above already shadow them.
    for start, end in [("login_item() {", "exists() {"),
                       ("ask_quit() {", "signal_app() {"),
                       ("login_record_absent() {", "remove_login() {"),
                       ("native_preferences() {", "standard_file_count() {"),
                       ("dock_entries() {", "refresh_dock() {"),
                       ("reset_privacy() {", "record() {")]:
        a = source.index(start)
        source = source[:a] + source[source.index(end, a):]
    for forbidden in ("com.victorrodrigues", "/usr/bin/trash", "tccutil", "LSSharedFileList",
                      "NSRunningApplication", "CFPreferences", "--siloquy-unregister-login", "/usr/bin/log show",
                      '"/Applications/Siloquy', r"^\/Volumes\/"):
        assert forbidden not in source, forbidden
    return source


class UninstallTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(prefix="Test Mac ", dir="/private/tmp")
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name)
        self.lib = self.home / "Library"
        self.lib.mkdir()
        self.support = self.lib / "Application Support"
        self.models = self.support / "FluidAudio/Models"
        self.app = self.home / "System Applications/Siloquy.app"
        self.second = self.home / "Applications/Siloquy.app"
        self.dev = self.home / "Applications/Siloquy Dev.app"
        self.bundle(self.dev, DOMAIN + ".dev")
        self.events = self.home / "events"
        self.images = []
        self.script = self.home / "uninstall.sh"
        self.script.write_text(temporary_script(self.home))

    def touch(self, path):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("fixture")
        return path

    def bundle(self, path, bundle_id=DOMAIN, native=False):
        metadata = {"CFBundleIdentifier": bundle_id}
        if native:
            metadata["SiloquyLoginRemovalVersion"] = 1
        self.touch(path / "Contents/Info.plist").write_bytes(plistlib.dumps(metadata))

    def image(self, name, writable=False, domain=DOMAIN, extra=False):
        path = self.home / "Volumes" / name
        self.bundle(path / "Siloquy.app", domain)
        (path / "Applications").symlink_to("/Applications")
        parts = [{"mount-point": str(path)}]
        if extra:
            parts.append({"mount-point": "/Volumes/Other"})
        self.images.append({"writeable": writable, "system-entities": parts})
        return path

    def invoke(self, *args, expected=0, **options):
        (self.home / "images").write_bytes(plistlib.dumps({"images": self.images}))
        env = dict(HOME=str(self.home), LOGIN_RESULT="none", STOP="quit", EJECT="ok", DENIED="",
                   RUNNING_APP=str(self.app), PREFS="ok", DOCK="ok")
        env.update(options)
        result = subprocess.run(["/bin/bash", self.script, *args], timeout=12, env=env,
                                capture_output=True, stdin=subprocess.DEVNULL, text=True)
        self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
        self.assertNotIn("type YES", result.stdout)
        self.assertTrue(self.dev.exists())
        return result.stdout + result.stderr

    def test_running_duplicates_busy_installer_and_repeated_run(self):
        self.bundle(self.app, native=True)
        self.bundle(self.second)
        for name in ["live", "standard", "host", "login"]:
            self.touch(self.home / name)
        files = [self.touch(self.support / DOMAIN / "History"),
                 self.touch(self.support / "Siloquy/Models/Gemma"),
                 self.touch(self.lib / "Caches" / DOMAIN / "download")]
        for name in ["parakeet-tdt-0.6b-v2", "parakeet-tdt-0.6b-v3", "silero-vad"]:
            files.append(self.touch(self.models / name / "model"))
        other = self.touch(self.models / "other/model")
        dev_file = self.touch(self.support / (DOMAIN + ".dev") / "History")
        mounts = [self.image("Siloquy 0.19.0 Beta 1"), self.image("Siloquy 0.18.1")]
        self.invoke(STOP="KILL", EJECT="busy")
        events = self.events.read_text().splitlines()
        self.assertEqual(events[:6], ["quit", "-TERM 100", "-KILL 100", "native", "legacy", "privacy"])
        self.assertEqual(sum("-force" in e for e in events), 2)
        self.assertEqual(events.count("preferences"), 2)
        self.assertTrue(other.is_file() and dev_file.is_file())
        for target in [self.app, self.second, *files, *mounts]:
            self.assertFalse(target.exists(), target)
        self.assertTrue((self.home / "Trash" / self.app.relative_to(self.home)).is_dir())
        self.invoke()

    def test_read_only_and_login_only(self):
        self.bundle(self.app, native=True)
        mount = self.image("Siloquy")
        for name in ["live", "login", "standard"]:
            self.touch(self.home / name)
        out = self.invoke("--check")
        self.assertIn("running", out)
        self.assertIn("Mounted installer", out)
        self.assertFalse(self.events.exists())
        self.invoke("--login-only")
        self.assertEqual(self.events.read_text().splitlines(), ["native", "legacy"])
        self.assertTrue(mount.exists() and self.app.exists() and (self.home / "live").exists())

    def test_app_running_directly_from_installer(self):
        mount = self.image("Siloquy 0.19.0 Beta 1")
        self.touch(self.home / "live")
        self.touch(self.home / "login")
        file = self.touch(self.support / DOMAIN / "History")
        self.invoke(RUNNING_APP=str(mount / "Siloquy.app"))
        events = self.events.read_text().splitlines()
        self.assertEqual(events[:3], ["quit", "legacy", "privacy"])
        self.assertTrue(events[3].startswith("detach "))
        self.assertFalse(mount.exists() or file.exists())

    def test_image_selection_and_normal_quit(self):
        self.bundle(self.app)
        self.touch(self.home / "live")
        keep = [self.image("Siloquy writable", writable=True), self.image("Siloquy other", extra=True),
                self.image("Siloquy Dev", domain=DOMAIN + ".dev"), self.image("Other Disk"),
                self.image("Siloquy no link")]
        (keep[-1] / "Applications").unlink()
        good = self.image("Siloquy 0.18.0")
        self.invoke()
        self.assertTrue(all(p.is_dir() for p in keep))
        self.assertFalse(good.exists())
        events = self.events.read_text()
        self.assertNotIn("native", events)
        self.assertNotIn("-TERM", events)
        self.assertNotIn("-force", events)

    def test_false_trash_success_preserves_profile(self):
        self.bundle(self.app)
        history = self.touch(self.support / DOMAIN / "History")
        out = self.invoke(expected=1, DENIED=str(self.app))
        self.assertIn("still installed", out)
        self.assertTrue(self.app.exists() and history.exists())

    def test_stuck_app_preserves_profile(self):
        self.bundle(self.app)
        self.touch(self.home / "live")
        history = self.touch(self.support / DOMAIN / "History")
        self.invoke(expected=1, STOP="never")
        self.assertTrue(self.app.exists() and history.exists())
        self.assertNotIn("privacy", self.events.read_text())

    def test_wrong_app_and_links_are_left_alone(self):
        self.bundle(self.app, DOMAIN + ".dev")
        history = self.touch(self.support / DOMAIN / "History")
        self.invoke(expected=1)
        self.assertTrue(history.is_file() and self.app.exists())

    def test_redirected_data_directory(self):
        target = self.touch(self.home / "unrelated/Logs/Siloquy/test")
        (self.lib / "Logs").symlink_to(target.parent.parent)
        self.invoke(expected=1)
        self.assertTrue(target.is_file())

    def test_inaccessible_running_bundle_is_never_signalled(self):
        self.touch(self.home / "live")
        history = self.touch(self.support / DOMAIN / "History")
        out = self.invoke(expected=1)
        self.assertIn("Cannot identify", out)
        self.assertTrue(history.exists())
        self.assertFalse(self.events.exists())

    def test_timeout_terminates_stalled_service(self):
        wrapper = SOURCE[SOURCE.index("bounded() {"):SOURCE.index("login_item() {")]
        result = subprocess.run(["/bin/bash", "-c", wrapper + "\nbounded 1 /bin/sleep 20"],
                                timeout=5, stdin=subprocess.DEVNULL)
        self.assertIn(result.returncode, (124, -14, 142))

    def test_helper_discards_profiles_without_hiding_error_or_exit_code(self):
        # Run only the isolated function, with a fixture in place of the binary.
        wrapper = SOURCE[SOURCE.index("unregister_login() {"):SOURCE.index("remove_login() {")]
        stub = r'''
is_app() { return 0; }
safe_path() { return 0; }
bounded() { shift; if [[ "$1" == codesign ]]; then return 0; fi; "$@"; }
'''
        exe = self.touch(self.app / "Contents/MacOS/Siloquy")
        exe.write_text('#!/bin/bash\n[[ "$LLVM_PROFILE_FILE" == /dev/null ]] || exit 3\n'
                       'echo "specific error" >&2\nexit 1\n')
        exe.chmod(0o700)
        result = subprocess.run(["/bin/bash", "-c", stub + wrapper + 'unregister_login "$1"', "_", self.app],
                                cwd="/", capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stderr.strip(), "specific error")

    def test_beta_error_one_requires_a_correlated_missing_record(self):
        # Exercise the actual PID capture, timeout wrapper call, message check
        # and JXA parser. Never query the machine's real system log.
        wrapper = SOURCE[SOURCE.index("login_record_absent() {"):SOURCE.index("remove_login() {")]
        wrapper = wrapper.replace("/usr/bin/log show", "fixture_log show")
        self.assertNotIn("/usr/bin/log", wrapper)
        stub = r'''
set -uo pipefail
is_app() { return 0; }
safe_path() { return 0; }
bounded() { shift; if [[ "$1" == codesign ]]; then return 0; fi; "$@"; }
fixture_log() {
    local actual
    actual=$(cat "$HOME/helper.pid")
    [[ "$*" == *"pid=$actual, uid=$EUID, type=app,"* ]] || return 91
    [[ "$*" == *"id=2.$id, code="* ]] || return 92
    sed "s/PID_TOKEN/$actual/g" "$HOME/fixture.ndjson"
    return "$LOG_STATUS"
}
'''
        exe = self.touch(self.app / "Contents/MacOS/Siloquy")
        exe.write_text('#!/bin/bash\n[[ "$1" == --siloquy-unregister-login ]] || exit 64\n'
                       'echo "$$" > "$HOME/helper.pid"\necho "$ERROR" >&2\nexit "$EXIT"\n')
        exe.chmod(0o700)
        request = dict(bootUUID="boot", processID=725, activityIdentifier=456,
                       eventMessage=f"unregisterLaunchItem: pid=PID_TOKEN, uid={os.geteuid()}, type=app, url=(null)")
        reply = dict(request, eventMessage=f"unregisterItem: failed, id=2.{DOMAIN}, code=record not found (-95)")
        error = "Launch at Login — service lookup failed (SMAppServiceErrorDomain 1)."

        def run(events, *, expected=1, message=error, helper=1, log_status=0):
            rows = "".join(json.dumps(row) + "\n" for row in events) if isinstance(events, list) else events
            (self.home / "fixture.ndjson").write_text(rows)
            env = dict(HOME=str(self.home), ERROR=message, EXIT=str(helper),
                       LOG_STATUS=str(log_status), id=DOMAIN, PATH="/usr/bin:/bin")
            result = subprocess.run(["/bin/bash", "-c", stub + wrapper + 'unregister_login "$1"', "_", self.app],
                                    env=env, cwd="/", capture_output=True, text=True, timeout=6)
            self.assertEqual(result.returncode, expected, result.stderr)
            self.assertEqual(result.stderr.strip(), message if expected else "")
            self.assertEqual(result.stdout, "")

        run([request, reply, {"count": 2, "finished": 1}], expected=0)
        run([dict(reply, activityIdentifier=42), request, reply], expected=0)
        run([request, reply], log_status=1)
        run([request, reply], helper=124, expected=124)
        run([request, reply], message=error.replace("service lookup failed", "still enabled"))
        run([request, reply], message=error.replace("Domain 1", "Domain 4"))
        for events in ([], [request], [reply], [reply, request], [request, request, reply],
                       [request, reply, reply], "invalid JSON", [dict(request, activityIdentifier=0),
                       dict(reply, activityIdentifier=0)], [dict(request, eventMessage="different user"), reply]):
            with self.subTest(events=events):
                run(events)
        for difference in (dict(bootUUID="other"), dict(processID=726), dict(activityIdentifier=457),
                           dict(eventMessage=reply["eventMessage"].replace(DOMAIN, DOMAIN + ".dev")),
                           dict(eventMessage=reply["eventMessage"].replace("record not found (-95)", "denied (1)"))):
            with self.subTest(difference=difference):
                run([request, dict(reply, **difference)])

    def test_login_retry_runs_after_legacy_removal_before_app_disappears(self):
        self.bundle(self.app, native=True)
        for name in ["login", "login-delayed"]:
            self.touch(self.home / name)
        out = self.invoke()
        self.assertIn("off after rechecking", out)
        self.assertNotIn("Incomplete", out)
        self.assertEqual(self.events.read_text().splitlines()[:4], ["native", "legacy", "native", "privacy"])

    def test_invalid_signature_is_not_retried(self):
        self.bundle(self.app, native=True)
        self.touch(self.home / "login-invalid")
        out = self.invoke("--login-only", expected=1)
        self.assertIn("signed login helper", out)
        self.assertEqual(self.events.read_text().splitlines(), ["native", "legacy"])

    def test_unverified_login_and_eject_failure_do_not_block_local_cleanup(self):
        self.bundle(self.app, native=True)
        self.touch(self.home / "login-denied")
        self.touch(self.home / "no-reset")
        image = self.image("Siloquy Beta")
        out = self.invoke(expected=1, LOGIN_RESULT="unresolved", EJECT="denied")
        self.assertIn("exit 1 after retry", out)
        self.assertNotIn("This copy cannot confirm", out)
        self.assertFalse(self.app.exists())
        self.assertTrue(image.exists())
        for message in ["login removal", "unresolved", "still mounted", "privacy permissions"]:
            self.assertIn(message, out)

    def test_orphaned_settings_and_partial_models(self):
        self.touch(self.home / "host")
        orphan = self.touch(self.models / "silero-vad/partial")
        self.invoke()
        self.assertFalse(orphan.exists())
        self.assertFalse((self.home / "host").exists())
        self.invoke()

    def test_settings_only_after_v3_leaves_everything_else_alone(self):
        files = [self.touch(self.home / "login"), self.touch(self.support / DOMAIN / "History"),
                 self.touch(self.models / "silero-vad/file"), self.image("Siloquy")]
        self.touch(self.home / "standard")
        out = self.invoke("--settings-only")
        self.assertIn("Settings reset complete", out)
        self.assertFalse((self.home / "standard").exists())
        self.invoke("--settings-only")
        self.assertEqual(self.events.read_text().splitlines(), ["preferences"])
        self.assertTrue(all(f.exists() for f in files))

    def test_settings_only_refuses_to_interrupt_running_app(self):
        self.bundle(self.app)
        self.touch(self.home / "live")
        prefs = self.touch(self.home / "standard")
        self.invoke("--settings-only", expected=1)
        self.assertTrue(prefs.exists() and self.app.exists())
        self.assertFalse(self.events.exists())

    def test_transient_stale_read_rechecks_without_false_failure(self):
        self.touch(self.home / "standard")
        out = self.invoke(PREFS="stale")
        self.assertIn("Verified no standard", out)
        self.assertNotIn("fallback", self.events.read_text())
        self.assertNotIn("Incomplete", out)

    def test_fallback_handles_standard_and_host_separately(self):
        prefs = [self.touch(self.home / name) for name in ("standard", "host")]
        out = self.invoke("--settings-only", PREFS="fallback")
        self.assertTrue(all(not p.exists() for p in prefs))
        self.assertEqual(self.events.read_text().count("fallback"), 2)
        self.assertIn("Settings reset complete", out)

    def test_retained_settings_are_distinct_from_read_errors(self):
        prefs = self.touch(self.home / "standard")
        self.touch(self.lib / "Preferences" / f"{DOMAIN}.plist").write_bytes(plistlib.dumps({"k": 1}))
        out = self.invoke("--settings-only", expected=1, PREFS="blocked")
        self.assertIn("macOS key count: 1", out)
        self.assertIn("Preferences file: absent", out)
        self.assertTrue(prefs.exists())
        out = self.invoke("--settings-only", expected=1, PREFS="unreadable")
        self.assertIn("Could not read standard settings after reset (exit 124)", out)
        self.assertNotIn("Settings reset complete", out)

    def test_missing_file_with_76_live_keys_is_inconclusive(self):
        self.touch(self.home / "standard")
        out = self.invoke("--settings-only", expected=1, PREFS="retained")
        self.assertIn("macOS key count: 76", out)
        self.assertIn("Preferences file: absent", out)
        self.assertNotIn("Settings reset complete", out)
        self.assertIn("Verified no Mac-specific", out)

    def retained_file(self, count=76):
        self.touch(self.home / "standard")
        plist = self.touch(self.lib / "Preferences" / f"{DOMAIN}.plist")
        plist.write_bytes(plistlib.dumps({f"private_key{i}": "private_value" for i in range(count)},
                                         fmt=plistlib.FMT_BINARY))
        return plist

    def test_persistent_76_keys_after_removing_the_app(self):
        plist = self.retained_file()
        original = plist.read_bytes()
        dev = self.touch(plist.with_name(f"{DOMAIN}.dev.plist"))
        other = self.touch(plist.with_name(f"{DOMAIN}.plist.bak"))
        out = self.invoke("--check", PREFS="retained")
        self.assertIn("Saved standard settings: 76", out)
        self.assertIn("keys on disk): 76", out)
        self.assertFalse(self.events.exists())
        self.touch(self.home / "no-reset")
        out = self.invoke(PREFS="retained")
        self.assertIn("No installed Siloquy app", out)
        self.assertIn("both still report 76", out)
        self.assertIn("Verified no standard", out)
        self.assertIn("Local cleanup complete", out)
        self.assertNotIn("private_", out)
        self.assertFalse(plist.exists())
        self.assertEqual((self.home / "Trash" / plist.relative_to(self.home)).read_bytes(), original)
        self.assertTrue(dev.exists() and other.exists())
        self.invoke(PREFS="retained")
        self.assertEqual(self.events.read_text().count("trash "), 1)

    def test_settings_recovery_preserves_app_models_history_and_login(self):
        self.bundle(self.app)
        keep = [self.touch(self.home / "login"), self.touch(self.support / DOMAIN / "History"),
                self.touch(self.models / "silero-vad/file"), self.touch(self.home / "tile")]
        plist = self.retained_file()
        out = self.invoke("--settings-only", PREFS="retained")
        self.assertIn("Settings reset complete", out)
        self.assertFalse(plist.exists())
        self.assertTrue(self.app.exists() and all(p.exists() for p in keep))

    def test_refresh_after_file_move_clears_stale_service_without_exporting_values_to_log(self):
        plist = self.retained_file()
        self.touch(self.home / "refreshable")
        out = self.invoke("--settings-only", PREFS="retained")
        events = self.events.read_text().splitlines()
        self.assertLess(events.index(f"trash {plist}"), events.index("refresh"))
        self.assertNotIn("private_", out)
        self.assertIn("Verified no standard", out)
        self.assertFalse(plist.exists())

    def test_already_absent_file_needs_refresh_only(self):
        self.touch(self.home / "standard")
        self.touch(self.home / "refreshable")
        out = self.invoke("--settings-only", PREFS="retained")
        self.assertNotIn("private_", out)
        self.assertIn("Verified no standard", out)
        self.assertNotIn("trash ", self.events.read_text())

    def test_persistent_keys_are_not_hidden_if_file_returns_or_service_is_stale(self):
        plist = self.retained_file()
        self.touch(self.home / "recreate")
        out = self.invoke("--settings-only", PREFS="retained", expected=1)
        self.assertTrue(plist.exists())
        self.assertIn("or the item reappeared", out)
        self.assertNotIn("Settings reset complete", out)
        (self.home / "recreate").unlink()
        self.touch(self.home / "delayed")
        out = self.invoke("--settings-only", PREFS="retained", expected=1)
        self.assertIn("file reappeared with 76 keys", out)
        self.assertTrue(plist.exists())
        self.assertNotIn("Settings reset complete", out)
        self.touch(self.home / "cached")
        out = self.invoke("--settings-only", PREFS="retained", expected=1)
        self.assertFalse(plist.exists())
        self.assertIn("Preferences file: absent", out)
        self.assertNotIn("Settings reset complete", out)

    def test_file_recovery_refuses_mismatched_counts_or_hard_links(self):
        plist = self.retained_file(count=75)
        out = self.invoke("--settings-only", PREFS="retained", expected=1)
        self.assertIn("Standard settings disagree", out)
        self.assertTrue(plist.exists())
        plist = self.retained_file()
        os.link(plist, self.home / "other.plist")
        out = self.invoke("--settings-only", PREFS="retained", expected=1)
        self.assertIn("Cannot safely move", out)
        self.assertTrue(plist.exists())
        self.assertNotIn("trash ", self.events.read_text())

    def test_stubborn_file_is_left_alone_if_app_relaunches(self):
        self.bundle(self.app)
        self.touch(self.home / "relaunch")
        plist = self.retained_file()
        out = self.invoke("--settings-only", PREFS="retained", expected=1)
        self.assertIn("Cannot confirm Siloquy is closed", out)
        self.assertTrue(plist.exists())
        self.assertNotIn("trash ", self.events.read_text())

    def test_file_recovery_reports_failed_trash(self):
        plist = self.retained_file()
        out = self.invoke("--settings-only", PREFS="retained", DENIED=str(plist), expected=1)
        self.assertIn("Could not move to Trash", out)
        self.assertTrue(plist.exists())
        self.assertNotIn("Settings reset complete", out)

    def test_empty_domain_replaces_76_keys_when_delete_silently_fails(self):
        settings = self.touch(self.home / "standard")
        out = self.invoke("--settings-only", PREFS="replace")
        self.assertIn("Settings reset complete", out)
        self.assertFalse(settings.exists())
        self.assertEqual(self.events.read_text().splitlines(), ["preferences", f"fallback {settings}", "replace"])

    def test_delayed_write_after_first_empty_read_is_cleared(self):
        settings = self.touch(self.home / "standard")
        out = self.invoke("--settings-only", PREFS="late")
        self.assertIn("Verified no standard", out)
        self.assertIn("fallback", self.events.read_text())
        self.assertFalse(settings.exists())

    def test_late_empty_read_gets_one_final_confirmation(self):
        self.touch(self.home / "standard")
        out = self.invoke("--settings-only", PREFS="settling")
        self.assertIn("Settings reset complete", out)
        self.assertEqual(self.events.read_text().splitlines().count("read"), 6)

    def test_file_only_keys_are_detected_without_leaking_names_or_values(self):
        plist = self.touch(self.lib / "Preferences" / f"{DOMAIN}.plist")
        for fmt in (plistlib.FMT_BINARY, plistlib.FMT_XML):
            plist.write_bytes(plistlib.dumps({f"private_key{i}": "private_value" for i in range(76)}, fmt=fmt))
            report = self.invoke("--check")
            self.assertIn("keys on disk): 76", report)
            self.assertFalse(self.events.exists())
            self.assertNotIn("private_", report)
        out = self.invoke("--settings-only", expected=1)
        self.assertIn("macOS key count: 0", out)
        self.assertIn("Preferences file: 76", out)
        self.assertNotIn("private_", out)
        plist.write_bytes(plistlib.dumps({}))
        self.assertIn("Settings reset complete", self.invoke("--settings-only"))

    def test_unreadable_or_redirected_plist_is_never_an_empty_domain(self):
        plist = self.touch(self.lib / "Preferences" / f"{DOMAIN}.plist")
        out = self.invoke("--settings-only", expected=1)
        self.assertIn("Could not verify", out)
        self.assertNotIn("Settings reset complete", out)
        target = self.touch(self.home / "other.plist")
        plist.unlink()
        plist.symlink_to(target)
        self.assertIn("Skipped redirected", self.invoke("--settings-only", expected=1))
        self.assertEqual(target.read_text(), "fixture")

    def test_check_reports_read_failure_without_reset(self):
        self.touch(self.home / "host")
        out = self.invoke("--check", expected=1, PREFS="unreadable")
        self.assertIn("Could not read standard settings", out)
        self.assertIn("Saved Mac-specific settings: 1", out)
        self.assertFalse(self.events.exists())

    def test_invalid_argument_never_uninstalls(self):
        self.bundle(self.app)
        self.invoke("--typo", expected=1)
        self.assertTrue(self.app.exists())
        self.assertFalse(self.events.exists())

    def test_dock_only_after_uninstall_leaves_files_and_settings_alone(self):
        files = [self.touch(self.home / "login"), self.touch(self.home / "standard"),
                 self.touch(self.support / DOMAIN / "History"), self.image("Siloquy")]
        self.touch(self.home / "tile")
        out = self.invoke("--check")
        self.assertIn("Saved Siloquy Dock entries: 1", out)
        self.assertFalse(self.events.exists())
        self.assertIn("Removed Siloquy from the Dock", self.invoke("--dock-only"))
        self.assertIn("No saved", self.invoke("--dock-only"))
        self.assertEqual(self.events.read_text().splitlines(), ["dock", "-TERM 102"])
        self.assertTrue(all(f.exists() for f in files))

    def test_dock_cleanup_runs_only_after_app_is_removed(self):
        self.bundle(self.app)
        tile = self.touch(self.home / "tile")
        self.invoke(expected=1, DENIED=str(self.app))
        self.assertTrue(tile.exists())
        self.invoke()
        self.assertFalse(tile.exists())
        self.assertEqual(self.events.read_text().splitlines()[-2:], ["dock", "-TERM 102"])

    def test_dock_left_alone_while_running_or_in_other_modes(self):
        self.bundle(self.app)
        self.touch(self.home / "live")
        tile = self.touch(self.home / "tile")
        self.invoke("--dock-only", expected=1)
        self.assertFalse(self.events.exists())
        (self.home / "live").unlink()
        self.invoke("--login-only")
        self.invoke("--settings-only")
        self.assertTrue(tile.exists())
        self.assertEqual(self.events.read_text().splitlines(), ["legacy"])

    def test_dock_read_write_and_refresh_errors(self):
        self.touch(self.home / "tile")
        self.invoke("--dock-only", expected=1, DOCK="unreadable")
        self.assertFalse(self.events.exists())
        out = self.invoke("--dock-only", expected=1, DOCK="retained")
        self.assertIn("Could not verify", out)
        out = self.invoke("--dock-only", expected=1, DOCK="refresh_failure")
        self.assertIn("Could not refresh", out)

    def test_dock_filter_preserves_native_tiles_and_order(self):
        # Exercise the real JXA filter using plist files. No preferences or
        # running Dock process are involved, even in the write path.
        js = SOURCE.split("<<'DOCK_JS'\n", 1)[1].split("\nDOCK_JS", 1)[0]
        js = js[js.index("function run(args)"):]
        js = js.replace('const domain = $("com.apple.dock")', 'const domain = args[4]')
        js = js[:js.index("    const user =")] + js[js.index("    const keys ="):]
        js = js[:js.index("    function load()")] + """
    function load() { return $.NSDictionary.dictionaryWithContentsOfFile(domain) }
""" + js[js.index("    function field"):]
        js = js.replace("$.CFPreferencesAppValueIsForced($(key), domain)", "false")
        js = js[:js.index("        $.CFPreferencesSetMultiple")] + """
        const output = original.mutableCopy
        output.addEntriesFromDictionary(changes)
        if (!output.writeToFileAtomically(domain, true)) throw Error("Cannot save fixture")
""" + js[js.index("    }\n    return count"):]
        self.assertNotIn("CFPreferences", js)
        self.assertNotIn("com.apple.dock", js)
        layout = self.home / "dock.plist"

        def apply(mode):
            return subprocess.check_output(
                ["/usr/bin/osascript", "-l", "JavaScript", "-", DOMAIN, mode, self.app, self.second, layout],
                input='ObjC.import("Foundation")\n' + js, text=True, timeout=5).strip()

        def tile(number, identifier=None, path=None):
            data = {"file-label": "Siloquy", "book": bytes(range(256))}
            if identifier:
                data["bundle-identifier"] = identifier
            if path:
                data["file-data"] = {"_CFURLString": path.as_uri() + "/"}
            return {"GUID": number, "tile-data": data, "tile-type": "file-tile"}

        self.bundle(self.second, DOMAIN + ".dev")
        target = tile(1, DOMAIN)
        broken = tile(2, path=self.app)
        keep = [tile(3, DOMAIN + ".dev", self.app), tile(4, "org.example.other"),
                tile(5, path=self.second), tile(6, path=self.home / "Elsewhere/Siloquy.app"),
                {"tile-type": "spacer-tile"}, tile(7)]
        original = {"persistent-apps": [keep[0], target, broken, target, *keep[1:]],
                    "recent-apps": [target], "persistent-others": [target], "tilesize": 48}
        layout.write_bytes(plistlib.dumps(original))
        self.assertEqual(apply("check"), "4")
        self.assertEqual(plistlib.loads(layout.read_bytes()), original)
        self.assertEqual(apply("clear"), "4")
        self.assertEqual(plistlib.loads(layout.read_bytes()),
                         {**original, "persistent-apps": keep, "recent-apps": []})
        self.assertEqual(apply("clear"), "0")


if __name__ == "__main__":
    unittest.main()

