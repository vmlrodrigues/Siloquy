"""Capture reproducible iPhone source with the reviewed decoder and neutral signing settings."""
import argparse
from pathlib import Path
import plistlib
import re
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED

import prepare

ROOT = Path(__file__).resolve().parents[1]
ROOT_FILES = (
    "project.yml", "prepare.sh", "ExportOptions.plist", "testflight.sh", "run-device.sh",
    "LocalTrials.yml", "EmberIcon.swift", "README.md", "CHANGELOG.md", "ARCHITECTURE.md",
    ".gitignore", "testflight.config.example", "LICENCE.txt",
    "Distribution/prepare.py", "Distribution/privacy_page.py", "Distribution/snapshot.py",
    "Distribution/verify.py", "Distribution/test_distribution.py", "Distribution/runtime.sha256",
    "Shortcuts/generate.py", "Shortcuts/test_workflow.py", "Shortcuts/README.md",
    "Trials/ModelTrial.swift", "Trials/TrialTests.swift", "Trials/Trials.yml", "Trials/README.md",
    "Trials/fetch.sh", "Trials/prepare-ios.sh", "Trials/run.sh", "Trials/weights.sha256",
    "Siloquy/iPhonePrivacy.txt", "Siloquy/Dictate with Siloquy.shortcut", "Siloquy/PrivacyInfo.xcprivacy",
)
SOURCE_DIRS = ("Shared", "Siloquy", "SiloquyWidget", "SiloquyTests", "SiloquyUITests", "SiloquyBench")


def inputs(root):
    yield root.parent / "LICENSE"
    yield root.parent / "docs/iphone-privacy.html"
    for name in ROOT_FILES:
        yield root / name
    for directory in SOURCE_DIRS:
        for path in sorted((root / directory).rglob("*.swift")):
            if "Fixtures" not in path.relative_to(root).parts:
                yield path
    assets = root / "Siloquy/Assets.xcassets"
    yield from sorted(p for p in assets.rglob("*") if p.suffix in (".png", ".json"))


def public_bytes(name, path):
    data = path.read_bytes()
    if name == "ios/project.yml":
        data, count = re.subn(rb'(?m)^( +DEVELOPMENT_TEAM:) .*$', rb'\1 ""', data)
        if count != 1:
            raise ValueError("Review signing settings in project.yml")
    elif name == "ios/ExportOptions.plist":
        options = plistlib.loads(data)
        options["teamID"] = "YOURTEAMID"
        options["provisioningProfiles"] = {key: "Your profile for " + key
                                           for key in options["provisioningProfiles"]}
        data = plistlib.dumps(options)
    return data


def snapshot(output, check=False, root=ROOT):
    paths = {}
    for path in inputs(root):
        if path.resolve() != path or not path.is_file():
            raise ValueError("Not a regular source input: " + str(path))
        paths[path.relative_to(root.parent).as_posix()] = path
    for name, path in prepare.runtime_files(root / "build/NanoRuntime").items():
        paths["ios/ThirdParty/NanoRuntime/" + name] = path
    with ZipFile(output, "r" if check else "x", compression=ZIP_DEFLATED) as archive:
        if check:
            if sorted(archive.namelist()) != sorted(paths):
                raise ValueError("Source list changed during build")
            for name, path in paths.items():
                if archive.read(name) != public_bytes(name, path):
                    raise ValueError("Source changed during build: " + name)
        else:
            for name, path in sorted(paths.items()):
                # Keep local file dates, ownership and extended attributes out.
                entry = ZipInfo(name)
                entry.external_attr = (0o100755 if name.endswith(".sh") else 0o100644) << 16
                archive.writestr(entry, public_bytes(name, path), compress_type=ZIP_DEFLATED)
    print("Verified" if check else "Captured", len(paths), "source files")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    snapshot(args.output, args.check)
