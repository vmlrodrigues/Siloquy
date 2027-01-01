"""Headless checks for the shared production and beta installer."""

import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import unittest

from package import APP_ID, HERE, LAYOUT, render_background, verify_distribution_app, volume_name


class PaperWaveTests(unittest.TestCase):
    release = {
        "CFBundleIdentifier": APP_ID,
        "CFBundleShortVersionString": "0.19.0",
        "CFBundleVersion": "0.19.0",
        "SiloquyBuildConditions": "ENABLE_NATIVE_SPEECH_ANALYZER SILOQUY_REDESIGN",
    }
    beta = {**release, "CFBundleVersion": "0.19.0b12",
            "SiloquyBuildConditions": release["SiloquyBuildConditions"] + " SILOQUY_PRIVATE_BETA"}

    def test_channel_names(self):
        self.assertEqual(volume_name(self.release, release_version="0.19.0"), "Siloquy 0.19.0")
        self.assertEqual(volume_name(self.beta, beta=True), "Siloquy 0.19.0 Beta 12")
        self.assertEqual(volume_name(self.beta), volume_name(self.beta, beta=True))

    def test_reject_incorrect_app_or_channel(self):
        with self.assertRaises(ValueError):
            volume_name({**self.release, "CFBundleIdentifier": APP_ID + ".dev"})
        with self.assertRaises(ValueError):
            volume_name(self.release, beta=True)
        with self.assertRaises(ValueError):
            volume_name(self.beta, release_version="0.19.0")
        with self.assertRaises(ValueError):
            volume_name(self.release, release_version="0.18.0")
        for build in ("0.18.0b1", "0.19.0b0", "0.19.0-dev", ""):
            with self.subTest(build=build), self.assertRaises(ValueError):
                volume_name({**self.beta, "CFBundleVersion": build})

    def test_layout(self):
        self.assertEqual(LAYOUT["window_rect"][1], (720, 460))
        self.assertEqual(LAYOUT["icon_size"], 160)
        self.assertEqual(LAYOUT["symlinks"], {"Applications": "/Applications"})
        self.assertEqual(LAYOUT["icon_locations"], {"Siloquy.app": (180, 191), "Applications": (540, 191)})

    def mac_project(self):
        project = HERE.parent.parent / "Siloquy.xcodeproj/project.pbxproj"
        data = plistlib.loads(subprocess.check_output(
            ["plutil", "-convert", "xml1", "-o", "-", project]))
        objects = data["objects"]
        root = objects[data["rootObject"]]
        app = next(objects[t] for t in root["targets"] if objects[t]["name"] == "VoiceInk")
        return objects, root, app

    def test_mac_versions_match_both_xcode_configurations_and_changelog(self):
        objects, _, app = self.mac_project()
        root = HERE.parent.parent
        snapshot = (root / "VERSION").read_text().strip()
        # Private snapshots add a build suffix at packaging time.
        match = re.fullmatch(r"(\d+\.\d+\.\d+)(b[1-9]\d*)?", snapshot)
        self.assertIsNotNone(match, snapshot)
        version, beta = match.groups()
        configs = objects[app["buildConfigurationList"]]["buildConfigurations"]
        settings = {objects[c]["name"]: objects[c]["buildSettings"] for c in configs}
        for name in ("Debug", "Release"):
            with self.subTest(configuration=name):
                self.assertEqual(settings[name]["MARKETING_VERSION"], version)
                self.assertEqual(settings[name]["CURRENT_PROJECT_VERSION"], version)
        if not beta:
            changes = (root / "CHANGES.md").read_text(encoding="utf-8")
            latest = next(line.split()[1] for line in changes.splitlines() if line.startswith("### "))
            self.assertEqual(latest, version)

    def test_release_project_enables_redesign_without_dev_or_beta_flags(self):
        objects, root, app = self.mac_project()
        flags = ""
        for owner in (root, app):
            configs = objects[owner["buildConfigurationList"]]["buildConfigurations"]
            settings = next(objects[c]["buildSettings"] for c in configs if objects[c]["name"] == "Release")
            flags = settings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"].replace("$(inherited)", flags)
        self.assertIn("SILOQUY_REDESIGN", flags.split())
        self.assertTrue({"DEBUG", "LOCAL_BUILD", "SILOQUY_PRIVATE_BETA"}.isdisjoint(flags.split()))
        self.assertEqual(settings["ASSETCATALOG_COMPILER_APPICON_NAME"], "AppIcon-Dev")
        info = plistlib.loads((HERE.parent.parent / settings["INFOPLIST_FILE"]).read_bytes())
        self.assertEqual(info["SiloquyBuildConditions"], "$(SWIFT_ACTIVE_COMPILATION_CONDITIONS)")

    def test_incorrect_or_missing_compile_conditions_fail_closed(self):
        for flags in ("", "ENABLE_NATIVE_SPEECH_ANALYZER", "SILOQUY_REDESIGN LOCAL_BUILD",
                      "SILOQUY_REDESIGN DEBUG", "SILOQUY_REDESIGN SILOQUY_PRIVATE_BETA"):
            with self.subTest(flags=flags), self.assertRaisesRegex(ValueError, "conditions"):
                verify_distribution_app(Path("Siloquy.app"), {**self.release, "SiloquyBuildConditions": flags})
        with self.assertRaisesRegex(ValueError, "conditions"):
            verify_distribution_app(Path("Siloquy.app"), {**self.beta, "SiloquyBuildConditions": "SILOQUY_REDESIGN"})

    def test_beta_and_release_reject_the_old_microphone_icon(self):
        microphone = {"CFBundleIconName": "AppIcon", "CFBundleIconFile": "AppIcon"}
        for channel in (self.beta, self.release):
            with self.subTest(channel=channel), self.assertRaisesRegex(ValueError, "waveform"):
                verify_distribution_app(Path("Siloquy.app"), {**channel, **microphone})

    def test_distribution_checks_artwork_even_with_correct_icon_name(self):
        icon = {"CFBundleIconName": "AppIcon-Dev", "CFBundleIconFile": "AppIcon-Dev"}
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp) / "Siloquy.app"
            resources = app / "Contents/Resources"
            resources.mkdir(parents=True)
            subprocess.run(["/bin/sh", "scripts/package-dev-icon.sh", resources],
                           cwd=HERE.parent.parent, check=True)
            for channel in (self.release, self.beta):
                verify_distribution_app(app, {**channel, **icon})
            (resources / "AppIcon-Dev.icns").write_bytes(b"wrong artwork")
            with self.assertRaisesRegex(ValueError, "artwork"):
                verify_distribution_app(app, {**self.release, **icon})

    def test_standard_and_retina_background(self):
        with tempfile.TemporaryDirectory() as tmp:
            image = render_background(Path(tmp))
            details = subprocess.check_output(
                ["/usr/bin/tiffutil", "-info", image], text=True, stderr=subprocess.STDOUT
            )
            for scale in (1, 2):
                self.assertIn(f"Image Width: {744 * scale} Image Length: {480 * scale}", details)
                self.assertIn(f"Resolution: {72 * scale}, {72 * scale}", details)

    def test_release_stops_after_verification_and_publish_never_rebuilds(self):
        def plan(target):
            return subprocess.check_output(
                ["make", "-n", target], cwd=HERE.parent.parent, text=True)

        build = plan("release")
        self.assertIn("scripts/package-dev-icon.sh", build)
        self.assertIn("scripts/dmg/verify-dmg.sh", build)
        for action in ("git push", "git tag", "gh release", "update_appcast", "deploy-docs"):
            self.assertNotIn(action, build)
        publish = plan("publish")
        self.assertNotIn("xcodebuild", publish)
        self.assertLess(publish.index("Explicit approval required"), publish.index("git push"))
        self.assertNotIn("deploy-docs", publish)
        live = publish.index("check_docs.py --live")
        self.assertLess(publish.index("check-publication.sh"), live)
        for step in ("update_appcast", "git tag", "git push", "gh release"):
            self.assertLess(live, publish.index(step))
        public_download = publish.index("check-download.sh")
        self.assertLess(publish.index("gh release create"), public_download)
        self.assertLess(public_download, publish.index("git commit"))
        self.assertLess(publish.index("git commit"), publish.rindex("git push"))

    def test_gatekeeper_checks_image_and_mounted_app_and_rejects_either_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            for tool in ("spctl", "hdiutil", "codesign", "xcrun", "plutil"):
                path = work / tool
                path.write_text("""#!/bin/bash
echo "${0##*/} $*" >> "$TMPDIR/log"
case ${0##*/} in
  plutil) echo 0.19.0 ;;
  spctl) test "$3" != "$REJECT" ;;
esac
""")
                path.chmod(0o700)
            for reject in ("open", "execute", "neither"):
                env = dict(os.environ, PATH=f"{work}:/usr/bin:/bin", TMPDIR=tmp, REJECT=reject)
                (work / "log").write_text("")
                result = subprocess.run(["bash", HERE / "verify-dmg.sh", "test.dmg", "0.19.0"], env=env)
                self.assertEqual(result.returncode == 0, reject == "neither")
                log = (work / "log").read_text()
                self.assertIn("spctl --assess --type open", log)
                if reject != "open":
                    self.assertRegex(log, r"spctl --assess --type execute .*siloquy-dmg\..*/Siloquy.app")
                    self.assertIn("hdiutil detach", log)
                self.assertFalse(list(work.glob("siloquy-dmg.*")))

    def test_only_unchanged_public_candidate_can_pass_preflight(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            fake_git = work / "git"
            fake_git.write_text("""#!/bin/bash
case $1 in
  branch) echo main ;;
  status|tag) exit 0 ;;
  rev-parse) echo abc ;;
  *) exit 1 ;;
esac
""")
            fake_git.chmod(0o700)
            (work / "docs").mkdir()
            for page in ("index", "guide"):
                (work / f"docs/{page}.html").write_text("Siloquy")
            for name in ("VERSION", "version"):
                (work / name).write_text("0.19.0")
            (work / "CHANGES.md").write_text("### 0.19.0\n")
            (work / "source").write_text("abc")
            (work / "test.dmg").write_bytes(b"installer")
            (work / "SHA256SUMS").write_bytes(subprocess.check_output(
                ["shasum", "-a", "256", "test.dmg"], cwd=work))
            def check():
                return subprocess.run(
                    ["bash", HERE / "check-publication.sh", ".", "0.19.0", "test.dmg"],
                    cwd=work, capture_output=True, env=dict(os.environ, PATH=f"{work}:/usr/bin:/bin"))

            self.assertEqual(check().returncode, 0)
            for name, stale in (("docs/guide.html", "0.19 beta"), ("source", "def"),
                                ("test.dmg", "unreviewed"), ("VERSION", "0.18.0")):
                before = (work / name).read_bytes()
                (work / name).write_text(stale)
                with self.subTest(name=name):
                    self.assertNotEqual(check().returncode, 0)
                (work / name).write_bytes(before)


if __name__ == "__main__":
    unittest.main()
