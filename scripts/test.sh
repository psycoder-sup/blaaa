#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
export CLANG_MODULE_CACHE_PATH="$PWD/build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/build/module-cache"
swift test --disable-sandbox --scratch-path "$PWD/build/swift"
python3 Tests/build_script_tests.py
python3 Tests/nano_setup_tests.py
