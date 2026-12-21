#!/bin/zsh
set -euo pipefail

directory="${1:-${BLAAA_NANO_MODEL_DIR:-$HOME/Library/Application Support/Blaaa/Models/Cohere-Nano/q8}}"
revision=e7abe35295a4d6e7cea3d8c81655f7223f10b31f
base="https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml/resolve/$revision/q8"
manifest="${0:A:h}/nano-model.sha256"
mkdir -p "$directory/.revisions"
staging="$(mktemp -d "$directory/.download.XXXXXXXX")"
generation=""
publishing=0
cleanup() {
    # The atomic rename consumes this link even if another installer has already replaced current.
    if [[ -n "$generation" && ( "$publishing" == 0 || -L "$staging/current" ) ]]; then
        rm -rf "$generation"
    fi
    rm -rf "$staging"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

while read -r checksum file; do
    mkdir -p "$staging/model/${file:h}"
    curl --fail --location --silent --show-error --retry 3 "$base/$file" -o "$staging/model/$file"
done < "$manifest"
(cd "$staging/model" && shasum -a 256 --check --status "$manifest") || {
    print -u2 'Cohere Nano: downloaded model failed checksum verification.'
    exit 1
}

active="$directory/current"
if [[ -e "$active" && ! -L "$active" ]]; then
    print -u2 'Cohere Nano: current already exists and is not a symbolic link.'
    exit 1
fi
generation="$(mktemp -d "$directory/.revisions/$revision.XXXXXXXX")"
ln -s ".revisions/${generation:t}" "$staging/current"
mv "$staging/model/"*(D) "$generation/"
publishing=1
mv -fh "$staging/current" "$active"
print -r -- "Cohere Transcribe 2 Nano: $active"
