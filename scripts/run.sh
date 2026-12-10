#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
if [[ -d build/pending/OptionTalk.app ]]; then
    ./scripts/build.sh --install-staged
fi
[[ -d build/OptionTalk.app ]] || ./scripts/build.sh
open "$PWD/build/OptionTalk.app" --args "$@"
