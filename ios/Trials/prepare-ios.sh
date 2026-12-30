#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ${1:-} == --app ]]; then
    bash prepare.sh
    exec xcodegen generate --spec LocalTrials.yml
fi
cd build/Trials
for arch in aarch64-apple-ios aarch64-apple-ios-sim; do
    (cd tinyasr && cargo build --release --features c-api --target "$arch")
done
mkdir -p Samples
cp -p en-*.wav pt-*.wav english.tzf vad.onnx Samples/
cp -Rp nano Samples/
mkdir -p SpeechOnly/Sources/SpeechOnly
cat > SpeechOnly/Package.swift <<'PKG'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "SpeechOnly", platforms: [.iOS(.v26)],
    products: [.library(name: "SpeechOnly", targets: ["SpeechOnly"])],
    dependencies: [.package(path: "../FluidAudio", traits: [])],
    targets: [.target(name: "SpeechOnly", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")])])
PKG
echo '@_exported import FluidAudio' > SpeechOnly/Sources/SpeechOnly/Export.swift
cd ../../Trials
xcodegen generate --spec Trials.yml
