# Blaaa for Mac updates

Blaaa 1.0.1 (build 14) is the first updater-capable build. To move from build 13, install the new signed DMG once. The menu bar icon offers **Check for Updates…**. **Software Update** in Settings controls background checks. The default interval is one day. Sparkle shows the new version and release notes, and asks before installing and relaunching. Blaaa waits for dictation, dictionary pronunciation capture, and pending insertion to finish before presenting update results or relaunching.

The update endpoint is `https://psycoder.dev/blaaa/appcast.xml`. It and the versioned DMGs are public HTTPS files. Sparkle receives no speech or transcript data and system profiling is disabled.

## Prepare a production build

1. Have the Blaaa release owner provision a dedicated Sparkle signing account in the release Keychain with the pinned Sparkle 2.11.0 `bin/generate_keys --account <blaaa-account>`. Back up its private key securely outside the repository and the website. Record its public key and the account name in the release configuration. Keep the same public key across releases.
2. Build the app for arm64 using the checked-in SwiftPM lockfile. Populate the staged bundle and copy `Resources/en.lproj` and `Resources/ko.lproj` into its Resources directory.
3. Before signing the outer app, run `BLAAA_SPARKLE_PUBLIC_KEY=<public-key> scripts/sparkle-bundle.sh release "$app" "$swift_scratch" "$developer_id"`. It embeds the pinned framework, signs its helpers first, and sets the stable feed and public key. For ad-hoc packaging candidates, use `local` instead of `release` and pass `-` as the identity. Candidates have no feed configuration.
4. Preserve the framework's symlinks when copying the app into the image. Scope bundle layout checks to allow `Contents/Frameworks/Sparkle.framework`, while verifying its nested signatures. Sign the app with hardened runtime and the DMG with Developer ID. Complete notarization and stapling through the distribution workflow.

## Prepare the first appcast with a release

The first public update item is Blaaa 1.0.2 (build 15). Start from a byte-for-byte snapshot of the current signed empty appcast. Obtain the snapshot and confirm its checksum against the release record before staging. Retain that snapshot, the signed build 14 installer and the record of its checksum.

Use the exact final build 15 DMG intended for the website, after notarization and stapling. Record the final DMG's SHA-256 and byte length. Keep the SwiftPM Sparkle artifact directory from the build, or resolve the same lockfile to obtain the pinned signing tools. Use a private staging directory with no existing `appcast.xml`.

```sh
scripts/sparkle-appcast.py \
  --sparkle-bin "$swift_scratch/artifacts/sparkle/Sparkle/bin" \
  --account "$blaaa_sparkle_account" \
  --previous "$current_signed_appcast" \
  --notes release-notes.md \
  --output "$release_dir/appcast.xml" \
  "$release_dir/Blaaa-1.0.2-15-macos-arm64.dmg"
```

The tool verifies the previous feed's embedded signature with the signing key that matches the DMG's embedded public key and requires the matching bundle identifier. Only build 15 can follow a signed empty feed. Once an item has been published, use the latest published signed appcast as `--previous`. The new build must exceed every build in that feed. The generator reads the build, version, minimum macOS, feed and public key from the final DMG. It verifies Developer ID signatures and stapling, signs and verifies the exact DMG bytes, and signs and verifies the new appcast with Sparkle. Release notes are embedded in the signed feed.

After publication is authorized, verify that the deployed feed still matches the input snapshot. Publish the exact DMG at its versioned enclosure URL under `https://psycoder.dev/blaaa/` and compare the retrieved length and SHA-256 with the final local image. Then atomically replace `appcast.xml` with the verified staged bytes. Retrieve it and check its checksum and signature. Preserve the published appcast, DMG, checksums and previous signed feed as release records. Any changes to the appcast or release notes require valid signatures over the resulting bytes.

## Recover a release

- If staging or the DMG upload fails before any release item is served, keep the signed empty feed in place. Fix the staging or upload failure and generate again from the verified current feed. If the feed write result is unclear, retrieve and verify its bytes before retrying.
- Once build 15 has been served, use the latest published signed nonempty feed as the history for every subsequent release. If deployment damaged the feed, restore the identical signed bytes of the latest published feed from the release record. If the enclosure is wrong or unavailable, restore the exact bytes referenced by that feed. Verify both against the recorded checksums and the feed's signatures.
- If the published app needs a fix, release a higher build with the same bundle identifier and Sparkle key. Retain the old installer and signed empty feed as records. If the latest published signed feed cannot be identified and verified, pause publication until its release record is recovered.

Sparkle reference. [Setup and signing](https://sparkle-project.org/documentation/), [publishing updates](https://sparkle-project.org/documentation/publishing/), [update settings](https://sparkle-project.org/documentation/customization/).

## Verify failure and deferral paths without opening the app

Use the Sparkle artifact from the pinned SwiftPM build.

```sh
python3 Tests/UpdaterHeadless/run.py "$swift_scratch/artifacts/sparkle/Sparkle"
```

The probe uses a console driver with Sparkle, loopback feeds, disposable signing keys, and non-browsable read-only synthetic DMGs. It checks the first-release generator, the no-update result for the signed empty feed, signature and bundle failures, upgrade discovery on build 14, and no update on the same or higher build. It also covers transport failure, HTTP 404, cancel, decline and the read-only diagnostic. A separate test drives Blaaa's deferral code with injected activity and a manual scheduler. The probes never open Blaaa, display an alert, download an enclosure, or install an update.

## Build 16 after the shipped DMG-only build 15

Build 15 shipped as a versioned download while the production feed remained signed and empty. To stage build 16 directly from that exact empty snapshot, additionally pass `--predecessor-image`, `--predecessor-sha256`, and `--predecessor-signature` from the preserved build 15 release record. The generator requires a signed/notarized 1.0.2 build 15 DMG with the same identifier, feed and public key, verifies its checksum and existing Sparkle signature, and permits only 1.0.3 build 16 in this bootstrap case. It does not synthesize a build 15 feed item. Nonempty feeds still require a strictly advancing build.

Production enclosures use `https://psycoder.dev/blaaa/downloads/VERSION-BUILD/Blaaa-VERSION-BUILD-macos-arm64.dmg`. Preserve the prior signed feed and shipped DMG; publish neither the staged feed nor the new download until separately coordinated.
