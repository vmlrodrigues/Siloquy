#!/bin/bash
# All models and compilers' products stay in the project's ignored scratch area.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/Trials
cd build/Trials
fluid=7e73ea3099706a21cf06e478c4440d1e9cdd0830
tiny=c2e03f26442ab2e4b9e14c3919a85eede2f86d84
nano=e7abe35295a4d6e7cea3d8c81655f7223f10b31f
checkout() {
    local repo="$1" rev="$2" dir="$3"
    if [[ ! -d "$dir/.git" ]]; then
        git init -q "$dir"
        git -C "$dir" remote add origin "https://github.com/$repo.git"
        if [[ "$dir" = tinyasr ]]; then
            git -C "$dir" config remote.origin.promisor true
            git -C "$dir" config remote.origin.partialclonefilter blob:none
            git -C "$dir" sparse-checkout set --no-cone '/src/' '/Cargo.toml' '/include/' '/LICENSE' \
                '/models/en-es-it-pt.tzf.gz' '/models/silero_vad.onnx.gz'
            git -C "$dir" fetch --depth 1 --filter=blob:none origin "$rev"
        else
            git -C "$dir" fetch --depth 1 origin "$rev"
        fi
        git -C "$dir" checkout --detach "$rev"
    fi
    [[ "$(git -C "$dir" rev-parse HEAD)" == "$rev" ]] || { echo "Wrong revision in $dir" >&2; exit 1; }
}
# Source archives include the exact decoder subset used to build the app.
if [[ ${1:-} != --app || ! -d ../../ThirdParty/NanoRuntime ]]; then
    checkout FluidInference/FluidAudio "$fluid" FluidAudio
fi
if [[ ${1:-} != --app ]]; then
    checkout dkaraush/tinyasr "$tiny" tinyasr
fi
download() {
    local dest="nano/q8/$1"
    if [[ ! -s "$dest" ]]; then
        mkdir -p "$(dirname "$dest")"
        curl --fail --location --retry 3 -o "$dest.part" \
            "https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml/resolve/$nano/q8/$1"
        mv "$dest.part" "$dest"
    fi
}
download vocab.json
for model in cohere_encoder_v3 cohere_cross_kv cohere_decoder_cache_external_v5_int8; do
    for part in analytics/coremldata.bin coremldata.bin metadata.json model.mil weights/weight.bin; do
        download "$model.mlmodelc/$part"
    done
done
if [[ ${1:-} = --app ]]; then
    grep '  nano/' ../../Trials/weights.sha256 | shasum -a 256 -c -
    exit 0
fi
shasum -a 256 -c ../../Trials/weights.sha256
(cd tinyasr && cargo build --offline --release --features c-api)
(cd FluidAudio && swift build --disable-default-traits --target FluidAudio -c release -j 6)
