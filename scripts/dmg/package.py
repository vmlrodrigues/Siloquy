# /// script
# requires-python = ">=3.11"
# dependencies = ["dmgbuild==1.6.7"]
# ///
"""Package an already signed Siloquy.app using the same Finder layout for every build."""

import argparse
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
APP_ID = "com.victorrodrigues.siloquy"
LAYOUT = {
    "format": "UDZO",
    "filesystem": "HFS+",
    "symlinks": {"Applications": "/Applications"},
    "default_view": "icon-view",
    "show_status_bar": False,
    "show_tab_view": False,
    "show_toolbar": False,
    "show_pathbar": False,
    "show_sidebar": False,
    "window_rect": ((240, 156), (720, 460)),
    "icon_locations": {"Siloquy.app": (180, 191), "Applications": (540, 191)},
    "grid_spacing": 80,
    "icon_size": 160,
    "text_size": 15,
    "show_icon_preview": True,
}


def volume_name(info, *, release_version=None, beta=False):
    if info.get("CFBundleIdentifier") != APP_ID:
        raise ValueError("Expected the distribution bundle ID " + APP_ID)
    version = info.get("CFBundleShortVersionString", "")
    build = info.get("CFBundleVersion", "")
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        raise ValueError(f"Unexpected marketing version {version!r}")
    match = re.fullmatch(re.escape(version) + r"b([1-9][0-9]*)", build)
    if release_version is not None and (version != release_version or build != version):
        raise ValueError(f"Expected release {release_version}, got {version} (build {build})")
    if match:
        return f"Siloquy {version} Beta {match[1]}"
    if beta:
        raise ValueError(f"Expected a beta build such as {version}b1, got {build!r}")
    if build != version:
        raise ValueError(f"Expected a matching build number for {version}, got {build!r}")
    return f"Siloquy {version}"


def render_background(work):
    subprocess.run(["/usr/bin/swift", HERE / "PaperWave.swift"], cwd=work, check=True)
    background = work / "background.tiff"
    subprocess.run(
        ["/usr/bin/tiffutil", "-cathidpicheck", "PaperWave.tiff", "PaperWave@2x.tiff",
         "-out", background],
        cwd=work, check=True,
    )
    return background


def verify_distribution_app(app, info):
    # These are the effective Swift conditions in the signed app, including any
    # command-line overrides. A legacy schema would drop beta History fields.
    beta = info["CFBundleVersion"] != info["CFBundleShortVersionString"]
    flags = set(info.get("SiloquyBuildConditions", "").split())
    if ("SILOQUY_REDESIGN" not in flags or flags & {"LOCAL_BUILD", "DEBUG", "CLOUDKIT_TEST"}
            or ("SILOQUY_PRIVATE_BETA" in flags) != beta):
        raise ValueError("Unexpected build conditions for this distribution channel")
    name = "AppIcon-Dev"
    if info.get("CFBundleIconName") != name or info.get("CFBundleIconFile") != name:
        raise ValueError("Siloquy requires the waveform icon")
    resources = app / "Contents/Resources"
    icon = resources / f"{name}.icns"
    if not icon.is_file() or (resources / "AppIcon.icns").exists():
        raise ValueError("Missing or conflicting waveform icon in the signed app")
    # A correctly named file can still contain the microphone or lack Retina sizes.
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(["/bin/sh", "scripts/package-dev-icon.sh", tmp],
                       cwd=HERE.parent.parent, check=True)
        if icon.read_bytes() != (Path(tmp) / icon.name).read_bytes():
            raise ValueError("Icon differs from the full-resolution waveform artwork")


def verify_payload(mount, settings):
    # dmgbuild doesn't propagate ditto's exit code. Check the copy before compression.
    root = Path(mount)
    if (root / "Applications").readlink() != Path("/Applications"):
        raise ValueError("Incorrect Applications shortcut")
    if (root / ".background.tiff").read_bytes() != Path(settings["background"]).read_bytes():
        raise ValueError("Incorrect Paper Wave artwork")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict",
                    root / "Siloquy.app"], check=True)


def main():
    from dmgbuild import build_dmg

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--release-version")
    mode.add_argument("--sign-beta", metavar="IDENTITY")
    parser.add_argument("--output", type=Path, help="Production DMG path")
    parser.add_argument("--directory", type=Path, default=Path(".dist"))
    args = parser.parse_args()
    if args.sign_beta == "":
        parser.error("A signing identity is required for a beta DMG")
    app = args.app.resolve()
    if app.name != "Siloquy.app" or not (app / "Contents/Info.plist").is_file():
        parser.error("Specify a signed distribution app with APP=/path/to/Siloquy.app")
    if (args.release_version is None) != (args.output is None):
        parser.error("--output and --release-version must be used together")
    with (app / "Contents/Info.plist").open("rb") as file:
        info = plistlib.load(file)
    try:
        title = volume_name(info, release_version=args.release_version, beta=bool(args.sign_beta))
        # Local previews can also package a previous release for rollback.
        if args.release_version is not None or info["CFBundleVersion"] != info["CFBundleShortVersionString"]:
            verify_distribution_app(app, info)
    except ValueError as error:
        parser.error(str(error))
    target = args.output or (args.directory / (title.replace(" ", "-") + ".dmg"))
    if target.suffix != ".dmg" or target.resolve().is_relative_to(app):
        parser.error("Output must be a .dmg outside the app bundle")
    if target.exists() or target.is_symlink():
        parser.error(f"Refusing to overwrite {target}")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=target.parent.resolve(), prefix=".paper-wave-") as tmp:
        work = Path(tmp)
        image = work / "Siloquy.dmg"
        settings = {
            **LAYOUT,
            "files": [str(app)],
            "background": str(render_background(work)),
            "create_hook": verify_payload,
        }
        build_dmg(str(image), title, settings=settings, lookForHiDPI=False)
        if args.sign_beta:
            subprocess.run(["/usr/bin/codesign", "--sign", args.sign_beta, "--timestamp",
                            "--identifier", APP_ID + ".installer", image], check=True)
            subprocess.run(["/usr/bin/codesign", "--verify", "--strict", image], check=True)
        subprocess.run(["/usr/bin/hdiutil", "verify", "-quiet", image], check=True)
        # Only expose a complete image. A concurrent build may already own this name.
        os.link(image, target)
    print(f"Created {target}")


if __name__ == "__main__":
    main()
