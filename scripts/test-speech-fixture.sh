#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
bundle="${1:-$PWD/build/OptionTalk.app}"
variant="${2:-warm}"
if [[ "${bundle:A}" == "$PWD/build/OptionTalk.app" ]]; then
    if pgrep -x OptionTalk >/dev/null; then
        print -u2 'Quit OptionTalk before testing the canonical bundle, or pass an isolated bundle path.'
        exit 1
    elif (( $? != 1 )); then
        exit 1
    fi
fi
[[ -x "$bundle/Contents/MacOS/OptionTalk" ]] || { print -u2 'Build the app first.'; exit 1; }
[[ "$variant" == warm || "$variant" == cold ]] || exit 1
logs="${bundle:A:h}/diagnostics/events.log"
mkdir -p build/fixtures
say -v Yuna -o "$PWD/build/fixtures/korean.aiff" '안녕하세요. 이것은 음성 인식 테스트입니다. 오늘 날씨가 좋습니다.'
before=0
[[ ! -f "$logs" ]] || before=$(wc -l < "$logs")
fixture_flags=()
if [[ "$variant" == cold ]]; then fixture_flags+=(--fixture-cold); fi
"$bundle/Contents/MacOS/OptionTalk" --speech-fixture "$PWD/build/fixtures/korean.aiff" "${fixture_flags[@]}" > "build/fixture-$variant.log" 2>&1
report="build/fixture-$variant-events.log"
tail -n +$((before + 1)) "$logs" > "$report"
count=$(rg -c FIXTURE_PASS "$report" || true)
[[ "$count" == 2 ]]
if rg -q FIXTURE_FAILED "$report"; then exit 1; fi
if [[ "$variant" == warm ]]; then rg -q 'FIXTURE_PASS.*preloaded=true session=1' "$report"
else rg -q 'FIXTURE_PASS.*preloaded=false session=1' "$report"
fi
rg -q 'FIXTURE_PASS.*preloaded=false session=2' "$report"
rg -q FIXTURE_NO_BUFFER_TIMEOUT_PASS "$report"
rg -q FIXTURE_EARLY_RELEASE_PASS "$report"
rg -q FIXTURE_EMPTY_FINALIZE_BLOCKED "$report"
print 'PASS: delayed and immediate file input, first-input timeout, quick release and empty finalization.'
