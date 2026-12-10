#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
app="$(./scripts/build.sh --app-path)"
if [[ -d "build/pending/${app:t}" ]]; then
    ./scripts/build.sh --install-staged
fi
[[ -d "$app" ]] || ./scripts/build.sh
open "$app" --args "$@"
