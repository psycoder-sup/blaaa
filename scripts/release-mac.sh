#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"

fail() {
    print -u2 -r -- "$1"
    exit 1
}

mode="${1:-}"
locales=(en ko)
case "$mode" in
    candidate|prepare) (( $# == 2 )) || fail "Usage: $0 $mode OUTPUT_DIRECTORY" ;;
    finalize) (( $# == 3 )) || fail "Usage: $0 finalize OUTPUT_DIRECTORY NOTARY_INPUT_DMG" ;;
    *) fail "Usage: $0 {candidate|prepare} OUTPUT_DIRECTORY | finalize OUTPUT_DIRECTORY NOTARY_INPUT_DMG" ;;
esac
output="${2:A}"
[[ -d "$output" ]] || fail "Choose an existing output directory."

developer_id='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
if [[ "$mode" == prepare ]]; then
    [[ -n "${BLAAA_SPARKLE_PUBLIC_KEY:-}" ]] ||
        fail "Set BLAAA_SPARKLE_PUBLIC_KEY to the provisioned Blaaa Sparkle public key."
    identity="${BLAAA_DEVELOPER_ID:-}"
    [[ "${#identity}" == 40 && "$identity" != *[^0-9A-F]* ]] ||
        fail "Set BLAAA_DEVELOPER_ID to the SHA-1 of a Developer ID Application signing identity."
    identities="$(security find-identity -v -p codesigning)"
    [[ "$identities" == *" $identity \"Developer ID Application: "* ]] ||
        fail "The selected Developer ID Application certificate and private key are unavailable."
fi

work="$(mktemp -d "$output/.blaaa-release.XXXXXXXX")"
mountpoint=""
cleanup() {
    if [[ -n "$mountpoint" && "$(stat -f %d "$mountpoint")" != "$(stat -f %d "$work")" ]]; then
        hdiutil detach "$mountpoint" || return 1
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT ZERR
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

app="$work/Blaaa.app"
verify_sparkle() {
    local bundle="$1" plist="$1/Contents/Info.plist"
    local framework="$bundle/Contents/Frameworks/Sparkle.framework" entry team requirement key
    local -a symlinks
    [[ -d "$framework" && ! -L "$framework" ]]
    symlinks=("$framework"/**/*(@DN))
    [[ "${#symlinks}" == 9 && -L "$framework/Versions/Current" &&
       "$(readlink "$framework/Versions/Current")" == B ]]
    for entry in Autoupdate Headers Modules PrivateHeaders Resources Sparkle Updater.app XPCServices; do
        [[ -L "$framework/$entry" && "$(readlink "$framework/$entry")" == "Versions/Current/$entry" ]]
    done
    [[ "$(plutil -extract CFBundleShortVersionString raw "$framework/Resources/Info.plist")" == 2.11.0 ]]
    local linked
    linked="$(xcrun otool -L "$bundle/Contents/MacOS/OptionTalk")"
    [[ "$linked" == *'@rpath/Sparkle.framework/Versions/B/Sparkle'* ]]

    for key in SUVerifyUpdateBeforeExtraction SURequireSignedFeed SURequireFeedBundleIdentifier; do
        [[ "$(plutil -extract "$key" raw -expect bool "$plist")" == true ]]
    done
    for key in SUAllowsKeyRotationBeforeExtraction SUAllowsAutomaticUpdates SUAutomaticallyUpdate SUEnableSystemProfiling; do
        [[ "$(plutil -extract "$key" raw -expect bool "$plist")" == false ]]
    done
    [[ "$(plutil -extract SUSignedFeedFailureExpirationInterval raw -expect integer "$plist")" == 0 ]]
    if [[ "$mode" == candidate ]]; then
        if plutil -extract SUFeedURL raw "$plist" >/dev/null 2>&1 ||
           plutil -extract SUPublicEDKey raw "$plist" >/dev/null 2>&1; then
            fail "Local candidates must have no Sparkle feed or update key."
        fi
    else
        [[ "$(plutil -extract SUFeedURL raw "$plist")" == https://psycoder.dev/blaaa/appcast.xml ]]
        key="$(plutil -extract SUPublicEDKey raw "$plist")"
        [[ "$key" =~ '^[A-Za-z0-9+/]{43}=$' && "$(print -rn -- "$key" | base64 -D | base64)" == "$key" ]]
        team="$(codesign --display --verbose=4 "$bundle" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
        [[ "$team" =~ '^[A-Z0-9]{10}$' ]]
        requirement="$developer_id and certificate leaf[subject.OU] = \"$team\""
        for entry in "$framework" "$framework/Versions/B/Autoupdate" \
            "$framework/Versions/B/Updater.app" "$framework"/Versions/B/XPCServices/*.xpc; do
            codesign --verify --strict --test-requirement "=$requirement" "$entry"
        done
    fi
    codesign --verify --deep --strict "$framework"
}

verify_app() {
    local bundle="$1" plist="$1/Contents/Info.plist" executable="$1/Contents/MacOS/OptionTalk"
    local signature relative locale table
    local -a expected actual
    expected=(
        Contents Contents/Info.plist Contents/MacOS Contents/MacOS/OptionTalk
        Contents/Resources Contents/Resources/Blaaa.icns Contents/Resources/FluidAudio-LICENSE.txt
        Contents/Resources/setup-nano-model.sh Contents/Resources/nano-model.sha256
        Contents/Frameworks Contents/Frameworks/Sparkle.framework
        Contents/_CodeSignature Contents/_CodeSignature/CodeResources
    )
    [[ ! -e "$bundle/Contents/CodeResources" ]] || expected+=(Contents/CodeResources)
    for locale in "${locales[@]}"; do
        relative="Contents/Resources/$locale.lproj"
        if [[ -d "$bundle/$relative" ]]; then
            expected+=("$relative")
            for table in "$bundle/$relative/"*.(strings|stringsdict)(N); do
                [[ -f "$table" ]] || fail "Expected a localized strings table."
                plutil -lint "$table"
                expected+=("$relative/${table:t}")
            done
        fi
    done
    for relative in "$bundle"/**/*(DN); do
        [[ "$relative" != "$bundle/Contents/Frameworks/Sparkle.framework/"* ]] || continue
        [[ ! -L "$relative" ]] || fail "Unexpected symbolic link in the app bundle."
        actual+=("${relative#"$bundle/"}")
    done
    diff -u <(printf '%s\n' "${expected[@]}" | LC_ALL=C sort) \
        <(printf '%s\n' "${actual[@]}" | LC_ALL=C sort)
    [[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == local.optiontalk.mac ]]
    [[ "$(plutil -extract CFBundleExecutable raw "$plist")" == OptionTalk ]]
    [[ "$(xcrun lipo -archs "$executable")" == arm64 ]]
    minimum="$(plutil -extract LSMinimumSystemVersion raw "$plist")"
    [[ "$(xcrun vtool -show-build "$executable" | awk '$1 == "minos" { print $2 }')" == "$minimum" ]]
    version="$(plutil -extract CFBundleShortVersionString raw "$plist")"
    build="$(plutil -extract CFBundleVersion raw "$plist")"
    [[ "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' && "$build" =~ '^[0-9]+$' ]]
    codesign --verify --deep --strict "$bundle"
    verify_sparkle "$bundle"
    if [[ "$mode" != candidate ]]; then
        codesign --verify --test-requirement "=${developer_id}" "$bundle"
        signature="$(codesign --display --verbose=4 "$bundle" 2>&1)"
        [[ "$signature" == *'(runtime)'* && "$signature" == *$'\n'Timestamp=* ]] ||
            fail "Developer ID signature must have hardened runtime and a secure timestamp."
    fi
}

verify_image() {
    local image="$1"
    hdiutil verify "$image"
    [[ "$(hdiutil imageinfo -plist "$image" | plutil -extract Format raw -)" == UDZO ]]
    if [[ "$mode" != candidate ]]; then
        codesign --verify --strict --test-requirement "=${developer_id}" "$image"
    fi
    mkdir "$work/mounted"
    mountpoint="$work/mounted"
    hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mountpoint" "$image"
    local -a visible=("$mountpoint"/*(N))
    [[ "${#visible}" == 3 && -d "$mountpoint/Blaaa.app" && ! -L "$mountpoint/Blaaa.app" ]]
    [[ -L "$mountpoint/Applications" && "$(readlink "$mountpoint/Applications")" == /Applications ]]
    cmp "$mountpoint/ThirdPartyNotices.txt" Resources/ThirdPartyNotices.txt
    [[ -f "$mountpoint/.DS_Store" && -f "$mountpoint/.background.tiff" ]]
    mkdir "$work/install"
    ditto "$mountpoint/Blaaa.app" "$work/install/Blaaa.app"
    hdiutil detach "$mountpoint"
    mountpoint=""
    verify_app "$work/install/Blaaa.app"
}

suffix=""
if [[ "$mode" == finalize ]]; then
    image="$work/Blaaa.dmg"
    cp "${3:A}" "$image"
    codesign --verify --strict --test-requirement "=${developer_id}" "$image"
    xcrun stapler staple "$image"
    xcrun stapler validate "$image"
    spctl --assess --type open --context context:primary-signature "$image"
else
    python3 -c 'import dmgbuild' 2>/dev/null || fail "Install the pinned DMG build dependencies in docs/mac-distribution.md."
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
    [[ ! -e "$bin/OptionTalk_OptionTalk.bundle" ]] ||
        fail "OptionTalk uses a SwiftPM resource bundle. Integrate its bundle lookup before packaging."
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    cp "$bin/OptionTalk" "$app/Contents/MacOS/"
    cp "$work/source/Resources/Info.plist" "$app/Contents/"
    cp "$work/source/Resources/Blaaa.icns" "$work/source/scripts/setup-nano-model.sh" \
        "$work/source/scripts/nano-model.sha256" "$app/Contents/Resources/"
    cp "$work/swift/checkouts/FluidAudio/LICENSE" "$app/Contents/Resources/FluidAudio-LICENSE.txt"
    for locale in "${locales[@]}"; do
        localized="$work/source/Resources/$locale.lproj"
        if [[ -d "$localized" ]]; then
            cp -R "$localized" "$app/Contents/Resources/"
        fi
    done
    signing=(--sign - --timestamp=none)
    suffix=-local-test
    if [[ "$mode" == prepare ]]; then
        "$work/source/scripts/sparkle-bundle.sh" release "$app" "$work/swift" "$identity"
        signing=(--sign "$identity" --timestamp)
        suffix=-notary-input
    else
        "$work/source/scripts/sparkle-bundle.sh" local "$app" "$work/swift" -
    fi
    codesign --force "${signing[@]}" --options runtime \
        --entitlements "$work/source/Resources/Release.entitlements" "$app"
    verify_app "$app"
    image="$work/Blaaa.dmg"
    mkdir "$work/dmg-tmp"
    TMPDIR="$work/dmg-tmp" python3 -m dmgbuild -s "$work/source/scripts/mac-dmg.py" \
        -D "notices=$work/source/Resources/ThirdPartyNotices.txt" -D "app=$app" -D "background=$work/source/Resources/InstallerBackground.png" Blaaa "$image"
    if [[ "$mode" == prepare ]]; then
        codesign --sign "$identity" --timestamp --identifier dev.psycoder.blaaa.dmg "$image"
    fi
    print -r -- "Source commit $revision"
fi

verify_image "$image"
filename="Blaaa-$version-$build-macos-arm64$suffix.dmg"
[[ ! -e "$output/$filename" && ! -L "$output/$filename" ]] ||
    fail "The output DMG already exists. Choose a different output directory."
ln -h "$image" "$output/$filename"
print -r -- "macOS $minimum or later · arm64 · Blaaa $version ($build)"
(cd "$output" && shasum -a 256 "$filename")
