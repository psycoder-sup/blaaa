#!/bin/zsh
set -euo pipefail

fail() {
    print -u2 -r -- "$1"
    exit 1
}

(( $# == 4 )) || fail "Usage: $0 {local|release} APP SWIFTPM_SCRATCH SIGNING_IDENTITY"
mode="$1"
app="$2"
identity="$4"
plist="$app/Contents/Info.plist"
source="$3/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
framework="$app/Contents/Frameworks/Sparkle.framework"
feed=https://psycoder.dev/blaaa/appcast.xml
public_key="${BLAAA_SPARKLE_PUBLIC_KEY:-}"

case "$mode" in
    release)
        [[ "$identity" =~ '^[A-Fa-f0-9]{40}$' ]] || fail "Release requires a Developer ID signing identity."
        identities="$(security find-identity -v -p codesigning)"
        [[ "$identities" == *" ${(U)identity} \"Developer ID Application: "* ]] ||
            fail "Release requires an available Developer ID Application signing identity."
        [[ -n "$public_key" ]] || fail "Set BLAAA_SPARKLE_PUBLIC_KEY to the provisioned Blaaa Sparkle public key."
        timestamp=--timestamp
        ;;
    local) timestamp=--timestamp=none ;;
    *) fail "Unknown Sparkle embedding mode: $mode" ;;
esac

[[ -f "$plist" && -d "$source" && ! -e "$framework" ]] || fail "Expected a fresh staged app and SwiftPM Sparkle artifact."
[[ "$(plutil -extract CFBundleShortVersionString raw "$source/Resources/Info.plist")" == 2.11.0 ]] ||
    fail "The framework does not match the pinned Sparkle release."
codesign --verify --deep --strict "$source"

if [[ "$mode" == release ]]; then
    [[ "$public_key" =~ '^[A-Za-z0-9+/]{43}=$' &&
       "$(print -rn -- "$public_key" | base64 -D | wc -c | tr -d ' ')" == 32 &&
       "$(print -rn -- "$public_key" | base64 -D | base64)" == "$public_key" ]] ||
        fail "BLAAA_SPARKLE_PUBLIC_KEY must be a canonical base64 32-byte Sparkle public key."
    [[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == local.optiontalk.mac ]] ||
        fail "Unexpected production bundle identifier."
    plutil -replace SUFeedURL -string "$feed" "$plist"
    plutil -replace SUPublicEDKey -string "$public_key" "$plist"
fi

mkdir -p "$app/Contents/Frameworks"
ditto "$source" "$framework"
version="$framework/Versions/Current"
for code in "$version/Autoupdate" "$version/Updater.app" "$version"/XPCServices/*.xpc "$version"; do
    codesign --force --sign "$identity" "$timestamp" --preserve-metadata=identifier,entitlements,flags,runtime "$code"
done
codesign --verify --deep --strict "$framework"
