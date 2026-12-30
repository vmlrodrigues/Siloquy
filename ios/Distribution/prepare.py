"""Materialise the pinned, offline subset of FluidAudio used by Siloquy."""
import hashlib
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / "build/Trials/FluidAudio"
OUTPUT = ROOT / "build/NanoRuntime"


def upstream(path):
    # Read from the verified commit, never a locally edited dependency.
    return subprocess.check_output(["git", "-C", CACHE, "show", f"HEAD:{path}"]).decode()


def declaration(source, start, indent=""):
    first = source.index(indent + start)
    end = source.index("\n" + indent + "}\n", first)
    return source[first:end + len(indent) + 2] + "\n"


def write(path, content):
    path.parent.mkdir(parents=True, exist_ok=True)
    if not path.exists() or path.read_bytes() != content.encode():
        path.write_bytes(content.encode())


def runtime_files(directory):
    # This manifest pins both the generated adaptation and the upstream files.
    files = {}
    for line in (ROOT / "Distribution/runtime.sha256").read_text().splitlines():
        digest, name = line.split()
        path = directory / name
        if (path.resolve() != path or not path.is_relative_to(directory)
                or name in files or not re.fullmatch(r"Package\.swift|Apache-2\.0\.txt|Sources/NanoRuntime/\w+\.swift", name)
                or not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest() != digest):
            raise ValueError("Unexpected decoder input: " + name)
        files[name] = path
    actual = {p.relative_to(directory).as_posix() for p in (directory / "Sources").rglob("*")
              if p.is_file() or p.is_symlink()}
    if len(actual) != 7 or actual | {"Package.swift", "Apache-2.0.txt"} != set(files):
        raise ValueError("Unexpected NanoRuntime source list")
    return files


def generate():
    revision = subprocess.check_output(["git", "-C", CACHE, "rev-parse", "HEAD"], text=True).strip()
    if f"fluid={revision}\n" not in (ROOT / "Trials/fetch.sh").read_text():
        raise ValueError("Unexpected FluidAudio revision")
    # Import only the decoder and its dependencies. In particular, do not link
    # the download manager, LFM3 disk space checks or bundled binary targets.
    sources = OUTPUT / "Sources/NanoRuntime"
    def swift(path):
        return upstream("Sources/FluidAudio/" + path + ".swift")

    selected = ["ASR/Cohere/Cohere" + name for name in
                ("AsrConfig", "Pipeline", "WindowReuseCache", "WordAligner")]
    selected += ["Shared/AppLogger", "Shared/Float16Conversion"]
    for path in selected:
        write(sources / (Path(path).name + ".swift"), swift(path))

    names = swift("ModelNames")
    types = swift("ASR/Parakeet/AsrTypes")
    repos = re.findall(r"^    case cohereTranscribe.*$", names, re.MULTILINE)
    if len(repos) != 3:
        raise ValueError("Review FluidAudio repository declarations")
    support = (
        "// Siloquy adaptation of FluidAudio ModelNames.swift and AsrTypes.swift.\n"
        "// Apache-2.0. Only Cohere names and the two timing structs are retained.\n"
        "import Foundation\npublic enum Repo: String, Sendable {\n" + "\n".join(repos) +
        "\n}\npublic enum ModelNames {\n" +
        declaration(names, "public enum CohereTranscribe {", "    ") + "}\n" +
        declaration(types, "public struct TokenTiming:") + declaration(types, "public struct WordTiming:")
    )
    write(sources / "CohereSupport.swift", support)
    expected = {Path(s).name + ".swift" for s in selected} | {"CohereSupport.swift"}
    if {p.name for p in sources.iterdir()} != expected:
        raise ValueError("Unexpected NanoRuntime sources. Recreate the generated package.")
    write(OUTPUT / "Package.swift", """// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "NanoRuntime", platforms: [.iOS(.v26)],
    products: [.library(name: "NanoRuntime", targets: ["NanoRuntime"])],
    targets: [.target(name: "NanoRuntime")])
""")
    write(OUTPUT / "Apache-2.0.txt", upstream("LICENSE"))


def prepare():
    bundled = ROOT / "ThirdParty/NanoRuntime"
    if bundled.is_dir():
        for name, path in runtime_files(bundled).items():
            write(OUTPUT / name, path.read_text())
    else:
        generate()
    runtime_files(OUTPUT)
    write(OUTPUT / "GPL-3.0.txt", (ROOT.parent / "LICENSE").read_text())


if __name__ == "__main__":
    prepare()
