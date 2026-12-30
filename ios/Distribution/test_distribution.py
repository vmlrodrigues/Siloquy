from datetime import datetime, timedelta, timezone
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
import unittest
from zipfile import ZipFile

import privacy_page
import prepare
import snapshot
import verify

ROOT = verify.ROOT


class DistributionTests(unittest.TestCase):
    def setUp(self):
        self.options = verify.plist(ROOT / "ExportOptions.plist")

    def test_preparation_cannot_submit_or_change_provisioning(self):
        script = (ROOT / "testflight.sh").read_text()
        for forbidden in ("-allowProvisioningUpdates", "testflight.config", "altool",
                          "-authenticationKey", "rm -rf", "CURRENT_PROJECT_VERSION="):
            self.assertNotIn(forbidden, script)
        self.assertLess(script.index("verify preflight"), script.index("xcodebuild archive"))
        self.assertLess(script.index("verify archive"), script.index("xcodebuild -exportArchive"))
        self.assertIn("verify ipa", script)
        self.assertIn("mktemp -d", script)
        self.assertEqual(subprocess.run(["bash", ROOT / "testflight.sh", "--upload"],
                                         capture_output=True).returncode, 2)

    def test_local_options_fail_closed(self):
        verify.local_only(self.options)
        for key, value in (("destination", "upload"), ("uploadSymbols", True),
                           ("manageAppVersionAndBuildNumber", True), ("signingStyle", "automatic"),
                           ("method", "development"), ("provisioningProfiles", {})):
            with self.subTest(key=key), self.assertRaises(ValueError):
                verify.local_only({**self.options, key: value})

    def test_wrong_widget_build_is_rejected(self):
        version, build = verify.version()
        info = dict(CFBundleIdentifier=verify.WIDGET, CFBundleVersion=build,
                    CFBundleShortVersionString=version)
        verify.check_bundle(info, verify.WIDGET)
        info["CFBundleVersion"] = str(int(build) - 1)
        with self.assertRaises(ValueError):
            verify.check_bundle(info, verify.WIDGET)

    def test_production_profile_must_match_signed_bundle_and_be_current(self):
        signed = {"application-identifier": self.options["teamID"] + "." + verify.APP,
                  "get-task-allow": False, "beta-reports-active": True}
        profile = dict(Name=self.options["provisioningProfiles"][verify.APP],
                       ExpirationDate=datetime.now(timezone.utc) + timedelta(days=1), Entitlements=signed)
        verify.check_signing(verify.APP, signed, profile, self.options, True)
        for key, value in (("Name", "Different"), ("ExpirationDate", datetime(2000, 1, 1)),
                           ("ProvisionedDevices", ["test"])):
            with self.subTest(key=key), self.assertRaises(ValueError):
                verify.check_signing(verify.APP, signed, {**profile, key: value}, self.options, True)
        for key, value in (("get-task-allow", True), ("beta-reports-active", False),
                           ("application-identifier", self.options["teamID"] + "." + verify.WIDGET)):
            with self.subTest(key=key), self.assertRaises(ValueError):
                verify.check_signing(verify.APP, {**signed, key: value}, profile, self.options, True)

    def test_source_includes_unsigned_inputs_without_private_files(self):
        with tempfile.TemporaryDirectory() as temp:
            archive = Path(temp) / "Source.zip"
            snapshot.snapshot(archive)
            snapshot.snapshot(archive, check=True)
            with ZipFile(archive) as source:
                names = source.namelist()
                for name in ("LICENSE", "ios/LICENCE.txt", "ios/Siloquy/NanoTranscriber.swift",
                             "ios/Trials/weights.sha256", "ios/Distribution/runtime.sha256",
                             "ios/ThirdParty/NanoRuntime/Apache-2.0.txt", "ios/ThirdParty/NanoRuntime/Package.swift",
                             "ios/Shortcuts/generate.py", "ios/Siloquy/" + verify.SHORTCUT, "ios/Distribution/prepare.py"):
                    self.assertIn(name, names)
                self.assertEqual(source.read("ios/LICENCE.txt"), (ROOT / "LICENCE.txt").read_bytes())
                self.assertEqual(source.read("LICENSE"), (ROOT.parent / "LICENSE").read_bytes())
                self.assertEqual(sum(n.startswith("ios/ThirdParty/NanoRuntime/Sources/") for n in names), 7)
                self.assertNotIn("ios/Distribution/TestFlight.md", names)
                self.assertIn(b'DEVELOPMENT_TEAM: ""', source.read("ios/project.yml"))
                public = plistlib.loads(source.read("ios/ExportOptions.plist"))
                self.assertEqual(public["teamID"], "YOURTEAMID")
                verify.local_only(public)
                for app_id, profile in public["provisioningProfiles"].items():
                    self.assertEqual(profile, "Your profile for " + app_id)
                self.assertFalse(any("Fixtures/" in n or "/build/" in n or
                                     n.endswith((".p8", ".wav", ".m4a", ".config")) for n in names))
            with ZipFile(archive, "a") as source:
                source.writestr("unexpected", "data")
            with self.assertRaises(ValueError):
                snapshot.snapshot(archive, check=True)

    def test_rebuilding_from_public_source_needs_no_private_decoder_cache(self):
        with tempfile.TemporaryDirectory() as temp:
            first, second = (Path(temp) / n for n in ("first.zip", "second.zip"))
            snapshot.snapshot(first)
            with ZipFile(first) as source:
                source.extractall(temp)
            extracted = Path(temp).resolve() / "ios"
            subprocess.run(["python3", "-B", "Distribution/prepare.py"], cwd=extracted, check=True)
            self.assertFalse((extracted / "build/Trials/FluidAudio").exists())
            snapshot.snapshot(second, root=extracted)
            self.assertEqual(first.read_bytes(), second.read_bytes())
            (extracted / "LICENCE.txt").write_text("changed")
            with self.assertRaisesRegex(ValueError, "LICENCE.txt"):
                snapshot.snapshot(first, check=True, root=extracted)

    def test_all_three_offline_notices_must_match(self):
        with tempfile.TemporaryDirectory() as temp:
            app = Path(temp)
            for name, path in (("LICENCE.txt", ROOT / "LICENCE.txt"), ("GPL-3.0.txt", ROOT.parent / "LICENSE"),
                               ("Apache-2.0.txt", prepare.OUTPUT / "Apache-2.0.txt")):
                shutil.copyfile(path, app / name)
            verify.check_licences(app)
            for path in app.iterdir():
                original = path.read_bytes()
                path.write_bytes(b"stale notice")
                with self.assertRaisesRegex(ValueError, path.name):
                    verify.check_licences(app)
                path.unlink()
                with self.assertRaisesRegex(ValueError, path.name):
                    verify.check_licences(app)
                path.write_bytes(original)

    def test_changed_or_extra_decoder_input_is_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            package = Path(temp).resolve() / "decoder"
            for name, path in prepare.runtime_files(prepare.OUTPUT).items():
                (package / name).parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(path, package / name)
            sources = package / "Sources/NanoRuntime"
            extra = sources / "Local.swift"
            extra.write_text("unexpected")
            with self.assertRaisesRegex(ValueError, "source list"):
                prepare.runtime_files(package)
            extra.unlink()
            (sources / "CohereSupport.swift").write_text("changed")
            with self.assertRaisesRegex(ValueError, "CohereSupport.swift"):
                prepare.runtime_files(package)

    def test_release_links_point_to_the_versioned_archive(self):
        version, build = verify.version()
        filename = f"Siloquy-iPhone-{version}-{build}-Source.zip"
        url = f"https://github.com/vmlrodrigues/Siloquy/releases/download/ios-v{version}-build.{build}/{filename}"
        self.assertIn(filename, (ROOT / "README.md").read_text())
        self.assertIn('source_zip="Siloquy-iPhone-$version-Source.zip"', (ROOT / "testflight.sh").read_text())
        # The local release checklist and full website are intentionally outside the ZIP.
        for path in (ROOT / "Distribution/TestFlight.md", ROOT.parent / "docs/iphone.html"):
            if path.exists():
                self.assertIn(url, path.read_text())

    def test_rejects_incomplete_or_changed_nano_payload(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            with self.assertRaisesRegex(ValueError, "contents"):
                verify.check_models(root)
            for line in (ROOT / "Trials/weights.sha256").read_text().splitlines():
                name = line.split()[1]
                if name.startswith("nano/"):
                    (root / name).parent.mkdir(exist_ok=True, parents=True)
                    (root / name).write_bytes(b"wrong")
            with self.assertRaisesRegex(ValueError, "hash"):
                verify.check_models(root)

    def test_same_privacy_text_in_app_and_website(self):
        page = privacy_page.PAGE.read_text()
        self.assertEqual(privacy_page.render(), page)
        for anchor in re.findall('href="#([^"]+)"', page):
            self.assertEqual(page.count(f'id="{anchor}"'), 1)
        self.assertIn("mailto:siloquy@jeunj.com", page)


if __name__ == "__main__":
    unittest.main()
