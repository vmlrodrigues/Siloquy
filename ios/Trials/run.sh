#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../build/Trials"
speak() {
    say -v "$1" -o "$2.aiff" "$3"
    afconvert -f WAVE -d LEI16@16000 -c 1 "$2.aiff" "$2.wav"
}
speak Karen en-tech "Please review the merge request before deploying the new version to production."
speak 'Joana (Portuguese (Portugal))' pt-simple "Amanhã vou ao mercado comprar pão e café."
if [[ ${1:-} = --app ]]; then exit 0; fi
gzip -dc tinyasr/models/en-es-it-pt.tzf.gz > english.tzf
gzip -dc tinyasr/models/silero_vad.onnx.gz > vad.onnx
speak Karen en-colour "The colour of the neighbour's front door is blue."
speak Karen en-repeat "Let's meet on Tuesday, sorry, Wednesday, at the office."
speak 'Joana (Portuguese (Portugal))' pt-tech "Podes verificar o código antes de instalar a nova versão?"
xcrun swiftc -O -parse-as-library -target arm64-apple-macosx14.0 -I FluidAudio/.build/release \
    -I FluidAudio/Sources/FastClusterWrapper/include -I FluidAudio/Sources/MachTaskSelfWrapper/include \
    -import-objc-header tinyasr/include/tinyasr.h ../../Trials/ModelTrial.swift FluidAudio/.build/release/*.o \
    tinyasr/target/release/libtinyasr.a -lc++ -framework Accelerate -o trial
./trial
