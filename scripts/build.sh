#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
export CLANG_MODULE_CACHE_PATH="$PWD/build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/build/module-cache"
app="$PWD/build/Blaaa.app"
# Updating an existing installation in place preserves its permission path.
if [[ ! -d "$app" && -d build/OptionTalk.app ]]; then
    app="$PWD/build/OptionTalk.app"
fi
pending="$PWD/build/pending/${app:t}"
mode="${1:-}"

if [[ "$mode" == --app-path ]]; then
    print -r -- "$app"
    exit 0
fi

ensure_not_running() {
    if pgrep -x OptionTalk >/dev/null; then
        print -u2 'Quit Blaaa before replacing its bundle. Existing app and permission identity were left untouched.'
        exit 1
    elif (( $? != 1 )); then
        print -u2 'Cannot check running processes. Existing app was left untouched; run from an authorized local terminal.'
        exit 1
    fi
}

replace_bundle() {
    local incoming="$1" destination="$2" backup=""
    if [[ -d "$destination" ]]; then
        backup="${destination%.app}-previous.app"
        if [[ -e "$backup" ]]; then backup="${destination%.app}-previous-$$.app"; fi
        mv "$destination" "$backup"
    fi
    if ! mv "$incoming" "$destination"; then
        if [[ -n "$backup" ]]; then mv "$backup" "$destination"; fi
        return 1
    fi
}

if [[ "$mode" == --install-staged ]]; then
    [[ -d "$pending" && -f build/pending/.bundle-inputs ]]
    ensure_not_running
    codesign --verify --deep --strict "$pending"
    existing_requirement="$(codesign -d -r- "$app" 2>&1 | sed -n '/^designated => /p')"
    pending_requirement="$(codesign -d -r- "$pending" 2>&1 | sed -n '/^designated => /p')"
    [[ -n "$existing_requirement" && "$existing_requirement" == "$pending_requirement" ]] || { print -u2 'Staged app signing identity did not match.'; exit 1; }
    ensure_not_running
    replace_bundle "$pending" "$app"
    mv build/pending/.bundle-inputs build/.bundle-inputs
    print "Installed: $app"
    exit 0
fi

[[ -z "$mode" || "$mode" == --stage ]] || { print -u2 "Unknown option: $mode"; exit 1; }
swift build --disable-sandbox --scratch-path "$PWD/build/swift" -c release -debug-info-format none
# Pin an existing real identity for this machine. Ad-hoc signing is an explicit opt-in:
# its designated requirement is a changing CDHash and invalidates stored TCC grants.
identity="${OPTIONTALK_SIGN_IDENTITY:-}"
if [[ -z "$identity" && -f build/.signing-identity ]]; then
    identity="$(cat build/.signing-identity)"
fi
if [[ -z "$identity" ]]; then
    identities=("${(@f)$(security find-identity -v -p codesigning | sed -nE 's/^[[:space:]]*[0-9]+\) ([0-9A-F]{40}) ".*"$/\1/p')}")
    if (( ${#identities} != 1 )) || [[ -z "${identities[1]}" ]]; then
        print -u2 'Set OPTIONTALK_SIGN_IDENTITY to one existing code-signing certificate SHA-1 (or explicitly - for ad-hoc).'
        exit 1
    fi
    identity="${identities[1]}"
fi
# Fail before touching the installed bundle when a restricted shell cannot see the keychain.
if [[ "$identity" != - ]] && ! security find-identity -v -p codesigning | /usr/bin/grep -Fq "$identity"; then
    print -u2 'The pinned signing identity is unavailable in this shell. Existing app was left untouched; run from an authorized local terminal.'
    exit 1
fi
localizations=(Resources/{en,ko}.lproj)
fingerprint="$(shasum -a 256 build/swift/release/OptionTalk Resources/Info.plist Resources/Blaaa.icns Package.resolved scripts/sparkle-bundle.sh Resources/{en,ko}.lproj/*.strings)"$'\n'"$identity"
if [[ -z "$mode" && -f build/.bundle-inputs && "$(cat build/.bundle-inputs)" == "$fingerprint" ]]; then
    if codesign --verify --deep --strict "$app"; then
        print "Unchanged signed app preserved: $app"
        exit 0
    fi
    print -u2 'Existing signature could not be verified. Refusing to overwrite it; investigate from an authorized local terminal.'
    exit 1
fi
if [[ -z "$mode" ]]; then ensure_not_running; fi
staging="$PWD/build/Blaaa-staging-$$.app"
trap 'rm -rf "$staging"' EXIT
mkdir -p "$staging/Contents/MacOS" "$staging/Contents/Resources"
cp build/swift/release/OptionTalk "$staging/Contents/MacOS/OptionTalk"
cp Resources/Info.plist "$staging/Contents/Info.plist"
cp Resources/Blaaa.icns "$staging/Contents/Resources/Blaaa.icns"
cp -R "$localizations[@]" "$staging/Contents/Resources/"
scripts/sparkle-bundle.sh local "$staging" "$PWD/build/swift" "$identity"
codesign --force --sign "$identity" --timestamp=none --identifier local.optiontalk.mac "$staging"
codesign --verify --deep --strict "$staging"
if [[ "$mode" == --stage ]]; then
    mkdir -p "${pending:h}"
    replace_bundle "$staging" "$pending"
    print -r -- "$fingerprint" > build/pending/.bundle-inputs
    print "Staged: $pending"
    exit 0
fi
ensure_not_running
replace_bundle "$staging" "$app"
print -r -- "$identity" > build/.signing-identity
print -r -- "$fingerprint" > build/.bundle-inputs
if [[ "$identity" == - ]]; then
    print -u2 'Ad-hoc signing selected: each changed build requires permission re-registration.'
fi
print "Built: $app"
