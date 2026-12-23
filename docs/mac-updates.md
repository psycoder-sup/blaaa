# Blaaa for Mac updates

Blaaa 1.0.1 (build 14) is the first updater-capable build. To move from build 13, install the new signed DMG once. The menu bar icon offers **Check for Updates…**. **Software Update** in Settings controls background checks. The default interval is one day. Sparkle shows the new version and release notes, and asks before installing and relaunching. Blaaa waits for dictation, dictionary pronunciation capture, and pending insertion to finish before presenting update results or relaunching.

The update endpoint is `https://psycoder.dev/blaaa/appcast.xml`. It and the versioned DMGs are public HTTPS files. Sparkle receives no speech or transcript data and system profiling is disabled.

## Prepare a production build

1. Have the Blaaa release owner provision a dedicated Sparkle signing account in the release Keychain with the pinned Sparkle 2.11.0 `bin/generate_keys --account <blaaa-account>`. Back up its private key securely outside the repository and the website. Record its public key and the account name in the release configuration. Keep the same public key across releases.
2. Build the app for arm64 using the checked-in SwiftPM lockfile. Populate the staged bundle and copy `Resources/en.lproj` and `Resources/ko.lproj` into its Resources directory.
3. Before signing the outer app, run `BLAAA_SPARKLE_PUBLIC_KEY=<public-key> scripts/sparkle-bundle.sh release "$app" "$swift_scratch" "$developer_id"`. It embeds the pinned framework, signs its helpers first, and sets the stable feed and public key. For ad-hoc packaging candidates, use `local` instead of `release` and pass `-` as the identity. Candidates have no feed configuration.
4. Preserve the framework's symlinks when copying the app into the image. Scope bundle layout checks to allow `Contents/Frameworks/Sparkle.framework`, while verifying its nested signatures. Sign the app with hardened runtime and the DMG with Developer ID. Complete notarization and stapling through the distribution workflow.

## Generate the appcast from the final DMG

Use the exact final DMG intended for the website, after stapling. Keep the SwiftPM Sparkle artifact directory from the build, or resolve the same lockfile to obtain the pinned signing tools.

```sh
scripts/sparkle-appcast.py \
  --sparkle-bin "$swift_scratch/artifacts/sparkle/Sparkle/bin" \
  --account "$blaaa_sparkle_account" \
  --previous first \
  --notes release-notes.md \
  --output "$release_dir/appcast.xml" \
  "$release_dir/Blaaa-1.0.1-14-macos-arm64.dmg"
```

For subsequent builds, pass the previous signed appcast path instead of `first`. The tool reads the app's build, version, minimum macOS, feed, and public key from the final DMG. It verifies Developer ID signatures and stapling, checks that the signing account matches the embedded key, requires a strictly increasing build, and signs and verifies the enclosure and appcast with Sparkle's official tool. The release notes are embedded in the signed feed. Retain the previous signed appcast and release DMG as release records.

Publish the same DMG bytes at the enclosure URL under `https://psycoder.dev/blaaa/` before replacing `appcast.xml`. Check the public artifact's hash against the local final image. Subsequent edits to the feed or release notes require regenerating and signing it.

Sparkle reference. [Setup and signing](https://sparkle-project.org/documentation/), [publishing updates](https://sparkle-project.org/documentation/publishing/), [update settings](https://sparkle-project.org/documentation/customization/).

## Verify failure and deferral paths without opening the app

Use the Sparkle artifact from the pinned SwiftPM build.

```sh
python3 Tests/UpdaterHeadless/run.py "$swift_scratch/artifacts/sparkle/Sparkle"
```

The probe uses a console driver with Sparkle, a loopback feed, a temporary signing key, and a non-browsable read-only DMG. It checks transport failure, HTTP 404, recovery to a signed feed, cancel, decline, and the read-only diagnostic. A separate test drives Blaaa's deferral code with injected activity and a manual scheduler. The tests do not open Blaaa, display an alert, or install an update.
