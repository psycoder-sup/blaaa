#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"

os_version="$(sw_vers -productVersion)"
if (( ${os_version%%.*} < 27 )); then
    print -u2 "The OptionTalk speech comparison requires macOS 27 or later (found $os_version)."
    exit 1
fi

output="$PWD/build/speech-comparison"
app="$output/OptionTalkSpeechDebug.app"
export CLANG_MODULE_CACHE_PATH="$output/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$output/module-cache"
swift build --disable-sandbox --scratch-path "$output/swift" -c debug -Xswiftc -DOPTIONTALK_SPEECH_COMPARISON

staging="$(mktemp -d "$output/staging.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
bundle="$staging/OptionTalkSpeechDebug.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp "$output/swift/debug/OptionTalk" "$bundle/Contents/MacOS/OptionTalkDebug"
cp Resources/SpeechComparisonInfo.plist "$bundle/Contents/Info.plist"
fixture="$bundle/Contents/Resources/KoreanComparison.aiff"
say -v Yuna -f Tests/SpeechComparison/KoreanComparison.txt -o "$fixture"
if ! LC_ALL=C afinfo "$fixture" | awk '/^audio packets: [1-9]/ { present = 1 } END { exit !present }'; then
    print -u2 "Yuna generated no audio. Build from a local macOS session with access to the system Yuna voice."
    exit 1
fi
/usr/bin/codesign --force --sign - --identifier local.optiontalk.mac.speech-debug "$bundle"
/usr/bin/codesign --verify --strict "$bundle"

if [[ -e "$app" ]]; then
    if pgrep -x OptionTalkDebug >/dev/null; then
        print -u2 "Quit OptionTalk Speech Debug before rebuilding that bundle."
        exit 1
    elif (( $? != 1 )); then
        print -u2 "Cannot check running debug processes. The existing debug bundle was preserved."
        exit 1
    fi
    mv "$app" "$staging/previous.app"
fi
if ! mv "$bundle" "$app"; then
    if [[ -e "$staging/previous.app" ]]; then mv "$staging/previous.app" "$app"; fi
    exit 1
fi
print "Built: $app"
