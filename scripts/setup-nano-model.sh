#!/bin/zsh
set -euo pipefail

directory="${1:-${BLAAA_NANO_MODEL_DIR:-$HOME/Library/Application Support/Blaaa/Models/Cohere-Nano/q8}}"
revision=e7abe35295a4d6e7cea3d8c81655f7223f10b31f
base="https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml/resolve/$revision/q8"
mkdir -p "$directory"
staging="$(mktemp -d "$directory/.download.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT

download() {
    local file="$1"
    mkdir -p "$staging/${file:h}"
    curl --fail --location --silent --show-error --retry 3 "$base/$file" -o "$staging/$file"
}

for model in cohere_encoder_v3 cohere_decoder_cache_external_v4; do
    for file in analytics/coremldata.bin coremldata.bin metadata.json model.mil weights/weight.bin; do
        download "$model.mlmodelc/$file"
    done
done
download vocab.json

# Publish vocab last. Blaaa uses it to decide if the model files are available.
for file in "$staging"/*.mlmodelc; do
    if [[ -d "$file" && -d "$directory/${file:t}" ]]; then
        cp -R "$file/." "$directory/${file:t}/"
    else
        mv -f "$file" "$directory/"
    fi
done
mv -f "$staging/vocab.json" "$directory/"
print -r -- "Cohere Transcribe 2 Nano: $directory"
