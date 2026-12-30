"""Local checks for the iPhone archive and the actual re-signed IPA."""
import argparse
from datetime import datetime, timezone
import hashlib
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile

import prepare

ROOT = Path(__file__).resolve().parents[1]
APP = "com.victorrodrigues.siloquy.ios"
WIDGET = APP + ".widget"
SHORTCUT = "Dictate with Siloquy.shortcut"


def check(condition, message):
    if not condition:
        raise ValueError(message)


def plist(path):
    return plistlib.loads(path.read_bytes())


def version():
    spec = (ROOT / "project.yml").read_text()
    def field(name, pattern):
        hits = re.findall(r'^\s*' + name + r': "(' + pattern + r')"$', spec, re.MULTILINE)
        check(len(hits) == 1, "Expected one shared " + name)
        return hits[0]
    return field("MARKETING_VERSION", r"\d+\.\d+\.\d+"), field("CURRENT_PROJECT_VERSION", r"\d+")


def local_only(options):
    check(options.get("destination") == "export", "Require a local export")
    check(options.get("method") == "app-store-connect", "Wrong distribution method")
    for option in ("uploadSymbols", "manageAppVersionAndBuildNumber"):
        check(options.get(option) is False, "Disable " + option)
    check(options.get("signingStyle") == "manual" and
          options.get("signingCertificate") == "Apple Distribution", "Check signing settings")
    profiles = options["provisioningProfiles"]
    check(set(profiles) == {APP, WIDGET} and len(set(profiles.values())) == 2,
          "Specify distinct distribution profiles for app and widget")


def check_bundle(info, identifier):
    check(info["CFBundleIdentifier"] == identifier, "Wrong bundle ID")
    check((info["CFBundleShortVersionString"], info["CFBundleVersion"]) == version(),
          "Unexpected version or build in " + identifier)
    if identifier == APP:
        check(info.get("CFBundleIcons") and info.get("NSMicrophoneUsageDescription") and
              info.get("NSSpeechRecognitionUsageDescription"), "Missing icon or usage description")
        check(info.get("NSSupportsLiveActivities") and info.get("UIBackgroundModes") == ["audio"],
              "Check Action Button configuration")


def check_signing(identifier, entitlements, profile, options, distribution):
    expected = options["teamID"] + "." + identifier
    expiry = profile["ExpirationDate"]
    if expiry.tzinfo is None:
        expiry = expiry.replace(tzinfo=timezone.utc)
    check(expiry > datetime.now(timezone.utc), "Expired profile for " + identifier)
    for signed in (entitlements, profile["Entitlements"]):
        check(signed.get("application-identifier") == expected, "Wrong signing ID for " + identifier)
        check(signed.get("get-task-allow") is (not distribution), "Unexpected debugging entitlement")
        if distribution:
            check(signed.get("beta-reports-active") is True, "Missing beta entitlement")
    if distribution:
        check(profile["Name"] == options["provisioningProfiles"][identifier],
              "Wrong distribution profile for " + identifier)
        check("ProvisionedDevices" not in profile and not profile.get("ProvisionsAllDevices"),
              "Expected App Store distribution")


def check_models(app):
    lines = (ROOT / "Trials/weights.sha256").read_text().splitlines()
    expected = {name: digest for digest, name in map(str.split, lines) if name.startswith("nano/")}
    actual = {p.relative_to(app).as_posix() for p in (app / "nano").rglob("*") if p.is_file()}
    check(len(expected) == 16 and actual == set(expected), "Unexpected Nano model contents")
    for name, digest in expected.items():
        sha = hashlib.sha256()
        with (app / name).open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                sha.update(chunk)
        check(sha.hexdigest() == digest, "Unexpected model hash for " + name)


def check_licences(app):
    sources = {
        "LICENCE.txt": ROOT / "LICENCE.txt",
        "GPL-3.0.txt": ROOT.parent / "LICENSE",
        "Apache-2.0.txt": prepare.runtime_files(prepare.OUTPUT)["Apache-2.0.txt"],
    }
    for name, source in sources.items():
        path = app / name
        check(path.is_file() and path.read_bytes() == source.read_bytes(), "Missing or changed " + name)


def check_files(app):
    for path in app.rglob("*"):
        check(not path.is_symlink() and path.suffix.lower() not in {
            ".p8", ".p12", ".config", ".wav", ".aiff", ".m4a", ".csv", ".xctest", ".tzf", ".onnx"
        } and path.name not in {"Fixtures", "Samples"}, "Unexpected bundle file " + path.name)
    check_models(app)
    check_licences(app)
    for source in (ROOT / "Siloquy" / SHORTCUT, ROOT / "Siloquy/iPhonePrivacy.txt"):
        check((app / source.name).read_bytes() == source.read_bytes(), "Mismatch in " + source.name)
    check(plist(app / "PrivacyInfo.xcprivacy") == plist(ROOT / "Siloquy/PrivacyInfo.xcprivacy"),
          "Missing or changed privacy manifest")
    actions = (app / "Metadata.appintents/extract.actionsdata").read_bytes()
    for intent in (b"ToggleBackgroundDictationIntent", b"StopDictationIntent", b"ConfirmDictationCopyIntent"):
        check(intent in actions, "Missing intent " + intent.decode())


def verify_app(app, options, distribution):
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    widget = app / "PlugIns/SiloquyWidget.appex"
    check(list((app / "PlugIns").glob("*.appex")) == [widget], "Unexpected extensions")
    for bundle, identifier in ((app, APP), (widget, WIDGET)):
        info = plist(bundle / "Info.plist")
        check_bundle(info, identifier)
        signed = subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", bundle])
        profile = subprocess.check_output(["security", "cms", "-D", "-i", bundle / "embedded.mobileprovision"])
        check_signing(identifier, plistlib.loads(signed), plistlib.loads(profile), options, distribution)
        binary = bundle / info["CFBundleExecutable"]
        symbols = subprocess.check_output(["xcrun", "nm", "-u", binary], text=True)
        # Smoke test for unwanted linked APIs. Review privacy changes separately.
        for symbol in ("VolumeAvailableCapacity", "volumeAvailableCapacity", "_mach_absolute_time",
                       "_statfs", "fileModificationDate", "systemUptime", "fastcluster"):
            check(symbol not in symbols, "Review linked API " + symbol)
        if identifier == WIDGET:
            check("NSUserDefaults" not in symbols, "Review widget's use of defaults")
        contents = binary.read_bytes()
        for flag in (b"-SyntheticSpeech", b"-SiloquyUITests", b"-PendingSpeechRecovery"):
            check(flag not in contents, "Simulator fixture in Release")
    check_files(app)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("step", choices=["version", "preflight", "archive", "ipa"])
    parser.add_argument("output", nargs="?", type=Path)
    args = parser.parse_args()
    if args.step == "version":
        print("-".join(version()))
        return
    out = args.output
    options = plist(out / "ExportOptions.plist")
    local_only(options)
    if args.step == "archive":
        archive = out / "Siloquy.xcarchive"
        for name in ("Siloquy.app", "SiloquyWidget.appex"):
            check((archive / "dSYMs" / (name + ".dSYM")).is_dir(), "Missing symbols for " + name)
        verify_app(archive / "Products/Applications/Siloquy.app", options, False)
    elif args.step == "ipa":
        with tempfile.TemporaryDirectory() as directory:
            subprocess.run(["ditto", "-x", "-k", out / "Export/Siloquy.ipa", directory], check=True)
            payload = Path(directory) / "Payload"
            check(list(payload.iterdir()) == [payload / "Siloquy.app"], "Unexpected payload")
            verify_app(payload / "Siloquy.app", options, True)
    print("Passed", args.step, *version())


if __name__ == "__main__":
    main()
