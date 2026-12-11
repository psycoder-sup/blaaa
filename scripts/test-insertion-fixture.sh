#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
fixture="$PWD/build/OptionTalkAXFixture.app"
mkdir -p "$fixture/Contents/MacOS" build/module-cache
cp Tests/InsertionFixture/Info.plist "$fixture/Contents/Info.plist"
xcrun swiftc -module-cache-path build/module-cache Tests/InsertionFixture/main.swift -o "$fixture/Contents/MacOS/OptionTalkAXFixture"
codesign --force --sign - "$fixture"
fixture_pid=''
trap 'if [[ -n "$fixture_pid" ]]; then kill "$fixture_pid" 2>/dev/null || true; fi' EXIT
mode="${1:-native}"
route="${2:-direct}"
report="$PWD/build/insertion-fixture-dom-$$.txt"
app_binary="$(./scripts/build.sh --app-path)/Contents/MacOS/OptionTalk"
if [[ "$mode" == companion-* ]]; then
    tester="${OPTIONTALK_FIXTURE_BINARY:-$PWD/build/pending/Blaaa.app/Contents/MacOS/OptionTalk}"
    [[ -x "$tester" ]] || { print -u2 "Stage Blaaa with ./scripts/build.sh --stage, or set OPTIONTALK_FIXTURE_BINARY."; exit 1; }
    scenario="${mode#companion-}"
    case "$scenario" in
        native|move|roundtrip|focus|recreate) mode=companion-native ;;
        secure) mode=companion-secure ;;
        web|web-move|web-focus|web-recreate) mode=companion-web ;;
        web-secure) mode=companion-web-secure ;;
        *) print -u2 "Unknown companion fixture: $scenario"; exit 1 ;;
    esac
    "$fixture/Contents/MacOS/OptionTalkAXFixture" "$mode" "$report" &
    fixture_pid=$!
    "$tester" --companion-fixture "$fixture_pid" "$report" "$scenario"
    exit
fi
"$fixture/Contents/MacOS/OptionTalkAXFixture" "$mode" "$report" &
fixture_pid=$!
sleep 1
if [[ "$mode" == session-native || "$mode" == session-web ]]; then
    tester="${OPTIONTALK_FIXTURE_BINARY:-$app_binary}"
    "$tester" --session-fixture "$fixture_pid" "$report" "$route" "${mode#session-}"
    exit
fi
result=0
"$app_binary" --insertion-fixture "$fixture_pid" "$route" || result=$?
if [[ "$mode" == web-* ]]; then
    [[ -f "$report" ]] || { print -u2 'DOM report missing'; exit 1; }
    dom=$(<"$report")
    print "Independent DOM state: $dom"
    if [[ "$route" == paste ]]; then [[ "$dom" == exact ]] || exit 1
    else [[ "$dom" == unchanged ]] || exit 1
    fi
fi
exit "$result"
