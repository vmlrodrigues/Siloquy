"""Stage an extracted private 0.18.1 tree with the E4B and Parakeet readers.

Run python3 scripts/dmg/stage_rollback.py path/to/0181 new-directory
before building a replacement rollback. The Beta 2 archive calls its
0.18.1 directory "rollback". Neither source archive needs changing.
Build the result with the classic compilation conditions.
"""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import tempfile


ROOT = Path(__file__).resolve().parents[2]
PROJECT = Path("Siloquy.xcodeproj/project.pbxproj")
LOCK = PROJECT.parent / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
AI = Path("Siloquy/Services/AIEnhancement")
SPEECH = Path("Siloquy/Transcription/FluidAudio")
ADAPTER = Path("scripts/dmg/RollbackParakeet.swift")
READERS = (
    Path("Siloquy/AppContainer.swift"),
    Path("Siloquy/Services/LocalModelFile.swift"),
    AI / "GemmaService.swift", AI / "LocalEngineLoader.swift", AI / "GemmaStorage.swift",
    SPEECH / "ParakeetRevision.swift", SPEECH / "ParakeetInstallation.swift",
)
# Only the original private rollback and its E4B-compatible Beta 2 rebuild.
ARCHIVES = {
    "0.17.1": {
        "GemmaService.swift": "3542e3b7c9e75e606225daf25cfc69f1622fe686d1e6501eb9020b1101416154",
        "LocalEngineLoader.swift": "4057c02683ec931378eb7c5c50f2a8177def40f7b5b1a4554f4bde8b77199dff",
    },
    "0.21.0": {
        "GemmaService.swift": "103023d8d4513232b48f92970ca594e5345c069ae5bd4e026b910e1e07e589d0",
        "LocalEngineLoader.swift": "624b51bde4cf70247ec787e9ce60ce7814bb87835b567603216728c7b04ecc59",
        "GemmaModelFile.swift": "f8ae0fa63f7bb28245803b477a6704c4d171e330729c95c6d8d760bc8a29e337",
    },
}


def runtime(lock):
    pin, = [p for p in lock["pins"] if p["identity"] == "litert-lm"]
    return pin


def patched(path, *changes):
    text = path.read_text()
    for before, after in changes:
        if text.count(before) != 1:
            raise ValueError(f"Unexpected 0.18.1 code in {path.name}.")
        text = text.replace(before, after)
    return text


def stage(source, destination):
    if destination.is_symlink():
        raise ValueError("Specify a new destination directory.")
    source, destination = source.resolve(), destination.resolve()
    if destination.exists() or source in destination.parents:
        raise ValueError("Specify a new directory outside the original source tree.")
    if ((source / "VERSION").read_text().strip() != "0.18.1"
            or not (source / "Siloquy/Services/RollbackPreferences.swift").is_file()
            or any(path.is_symlink() for path in source.rglob("*"))):
        raise ValueError("Expected an unmodified private 0.18.1 source directory.")

    # Validate the entire overlay before creating any output.
    for path in (*READERS, ADAPTER):
        if not (ROOT / path).is_file():
            raise FileNotFoundError(ROOT / path)

    lock = json.loads((source / LOCK).read_text())
    old, new = runtime(lock), runtime(json.loads((ROOT / LOCK).read_text()))
    version = old["state"]["version"]
    if (old["location"] != new["location"] or version not in ARCHIVES
            or new["state"]["version"] != "0.21.0"):
        raise ValueError("Unrecognised LiteRT-LM pins. Recheck model compatibility.")
    for name, expected in ARCHIVES[version].items():
        if hashlib.sha256((source / AI / name).read_bytes()).hexdigest() != expected:
            raise ValueError(f"Unexpected 0.18.1 source for {name}.")

    # Preserve the classic UI, settings migration and every other pin.
    project = patched(source / PROJECT, (f"version = {version};", "version = 0.21.0;"))
    old["state"] = new["state"]
    lock.pop("originHash", None)  # SwiftPM recalculates this from the new requirements.
    lock["version"] = 2
    manager = SPEECH / "FluidAudioModelManager.swift"
    service = SPEECH / "FluidAudioTranscriptionService.swift"
    # Only replace lookup and inference. Explicit downloads stay with the classic SDK.
    lookup = patched(source / manager,
                     ("AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: version), version: version)",
                      "RollbackParakeet.modelsExist(for: version)"),
                     ("if isRetry {", "if isRetry || RollbackParakeet.needsRepair(for: version) {"))
    loader = patched(source / service,
                     ("AsrModels.downloadAndLoad(\n                configuration: nil,\n"
                      "                version: version\n            )", "RollbackParakeet.load(for: version)"))

    # Keep the destination absent until every change is ready, even if copying
    # fails halfway. A retry can then use the same destination.
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent) as tmp:
        staged = Path(tmp) / "rollback"
        shutil.copytree(source, staged)
        (staged / PROJECT).write_text(project)
        (staged / LOCK).write_text(json.dumps(lock, indent=2) + "\n")
        (staged / manager).write_text(lookup)
        (staged / service).write_text(loader)
        if "GemmaModelFile.swift" in ARCHIVES[version]:
            (staged / AI / "GemmaModelFile.swift").unlink()
        for path in READERS:
            shutil.copyfile(ROOT / path, staged / path)
        shutil.copyfile(ROOT / ADAPTER, staged / SPEECH / ADAPTER.name)
        staged.rename(destination)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    stage(args.source, args.destination)
