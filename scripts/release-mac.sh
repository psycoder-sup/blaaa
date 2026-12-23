#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"

fail() {
    print -u2 -r -- "$1"
    exit 1
}

mode="${1:-}"
case "$mode" in
    candidate|prepare) (( $# == 2 )) || fail "Usage: $0 $mode OUTPUT_DIRECTORY" ;;
    finalize) (( $# == 3 )) || fail "Usage: $0 finalize OUTPUT_DIRECTORY NOTARY_INPUT_ZIP" ;;
    *) fail "Usage: $0 {candidate|prepare} OUTPUT_DIRECTORY | finalize OUTPUT_DIRECTORY NOTARY_INPUT_ZIP" ;;
esac
output="${2:A}"
[[ -d "$output" ]] || fail "Choose an existing output directory."

developer_id='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
if [[ "$mode" == prepare ]]; then
    identity="${BLAAA_DEVELOPER_ID:-}"
    [[ "${#identity}" == 40 && "$identity" != *[^0-9A-F]* ]] ||
        fail "Set BLAAA_DEVELOPER_ID to the SHA-1 of a Developer ID Application signing identity."
    identities="$(security find-identity -v -p codesigning)"
    [[ "$identities" == *" $identity \"Developer ID Application: "* ]] ||
        fail "The selected Developer ID Application certificate and private key are unavailable."
fi

work="$(mktemp -d "$output/.blaaa-release.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT ZERR
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

app="$work/Blaaa.app"
verify_app() {
    local bundle="$1" plist="$1/Contents/Info.plist" executable="$1/Contents/MacOS/OptionTalk"
    local signature relative
    local -a expected
    expected=(
        Contents Contents/Info.plist Contents/MacOS Contents/MacOS/OptionTalk
        Contents/Resources Contents/Resources/Blaaa.icns Contents/Resources/FluidAudio-LICENSE.txt
        Contents/Resources/setup-nano-model.sh Contents/Resources/nano-model.sha256
        Contents/_CodeSignature Contents/_CodeSignature/CodeResources
    )
    [[ ! -e "$bundle/Contents/CodeResources" ]] || expected+=(Contents/CodeResources)
    for relative in "$bundle"/**/*(DN); do
        [[ ! -L "$relative" ]] || fail "Unexpected symbolic link in the app bundle."
    done
    diff -u <(printf '%s\n' "${expected[@]}" | LC_ALL=C sort) \
        <(cd "$bundle" && printf '%s\n' **/*(DN) | LC_ALL=C sort)
    [[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == local.optiontalk.mac ]]
    [[ "$(plutil -extract CFBundleExecutable raw "$plist")" == OptionTalk ]]
    [[ "$(xcrun lipo -archs "$executable")" == arm64 ]]
    minimum="$(plutil -extract LSMinimumSystemVersion raw "$plist")"
    [[ "$(xcrun vtool -show-build "$executable" | awk '$1 == "minos" { print $2 }')" == "$minimum" ]]
    version="$(plutil -extract CFBundleShortVersionString raw "$plist")"
    build="$(plutil -extract CFBundleVersion raw "$plist")"
    [[ "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' && "$build" =~ '^[0-9]+$' ]]
    codesign --verify --deep --strict "$bundle"
    if [[ "$mode" != candidate ]]; then
        codesign --verify --test-requirement "=${developer_id}" "$bundle"
        signature="$(codesign --display --verbose=4 "$bundle" 2>&1)"
        [[ "$signature" == *'(runtime)'* && "$signature" == *$'\n'Timestamp=* ]] ||
            fail "Developer ID signature must have hardened runtime and a secure timestamp."
    fi
}

unpack_app() {
    local archive="$1" directory="$2"
    mkdir "$directory"
    ditto -x -k "$archive" "$directory"
    local -a files=("$directory"/*(DN))
    [[ "${#files}" == 1 && -d "$directory/Blaaa.app" && ! -L "$directory/Blaaa.app" ]] ||
        fail "Expected a ZIP containing only Blaaa.app."
}

suffix=""
if [[ "$mode" == finalize ]]; then
    unpack_app "${3:A}" "$work/input"
    app="$work/input/Blaaa.app"
    verify_app "$app"
    xcrun stapler staple "$app"
else
    revision="$(git rev-parse HEAD)"
    mkdir "$work/source"
    git archive "$revision" | tar -xf - -C "$work/source"
    export CLANG_MODULE_CACHE_PATH="$work/module-cache"
    export SWIFTPM_MODULECACHE_OVERRIDE="$work/module-cache"
    swift build --package-path "$work/source" --scratch-path "$work/swift" \
        --cache-path "${BLAAA_SWIFTPM_CACHE:-$work/cache}" --manifest-cache local \
        --only-use-versions-from-resolved-file --skip-update --disable-sandbox \
        -Xswiftc -file-prefix-map -Xswiftc "$work=/BlaaaBuild" \
        --triple arm64-apple-macosx -c release -debug-info-format none --product OptionTalk
    bin="$(swift build --package-path "$work/source" --scratch-path "$work/swift" \
        --triple arm64-apple-macosx -c release --show-bin-path)"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    cp "$bin/OptionTalk" "$app/Contents/MacOS/"
    cp "$work/source/Resources/Info.plist" "$app/Contents/"
    cp "$work/source/Resources/Blaaa.icns" "$work/source/scripts/setup-nano-model.sh" \
        "$work/source/scripts/nano-model.sha256" "$app/Contents/Resources/"
    cp "$work/swift/checkouts/FluidAudio/LICENSE" "$app/Contents/Resources/FluidAudio-LICENSE.txt"
    signing=(--sign - --timestamp=none)
    suffix=-local-test
    if [[ "$mode" == prepare ]]; then
        signing=(--sign "$identity" --timestamp)
        suffix=-notary-input
    fi
    codesign --force "${signing[@]}" --options runtime \
        --entitlements "$work/source/Resources/Release.entitlements" "$app"
    verify_app "$app"
    print -r -- "Source commit $revision"
fi

filename="Blaaa-$version-$build-macos-arm64$suffix.zip"
ditto -c -k --norsrc --noextattr --noacl --keepParent "$app" "$work/$filename"
unpack_app "$work/$filename" "$work/extracted"
app="$work/extracted/Blaaa.app"
verify_app "$app"
if [[ "$mode" == finalize ]]; then
    xcrun stapler validate "$app"
    syspolicy_check distribution "$app"
fi

[[ ! -e "$output/$filename" && ! -L "$output/$filename" ]] ||
    fail "The output ZIP already exists. Choose a different output directory."
ln -h "$work/$filename" "$output/$filename"
print -r -- "macOS $minimum or later · arm64 · Blaaa $version ($build)"
(cd "$output" && shasum -a 256 "$filename")
