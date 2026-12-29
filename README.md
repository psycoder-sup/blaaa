[English](README.md) | [한국어](README.ko.md)

# Blaaa

Hold Option, speak, and release to insert your words into a supported Mac text field. Blaaa is a native macOS dictation app with local Apple and optional Cohere Nano recognition, a live transcript, and a user dictionary.

For example, put the caret in a message, hold the left Option key, say "I'll be there in five minutes," and release. Blaaa transcribes your speech. It does not rewrite your message or execute spoken instructions.

## Download and requirements

[Download Blaaa for Mac](https://psycoder.dev/blaaa/#download). Open the DMG, drag Blaaa to Applications, and launch it there.

- The distributed app requires Apple silicon and macOS 27.0 or later.
- Find the currently published release on the official [download page](https://psycoder.dev/blaaa/) and [update feed](https://psycoder.dev/blaaa/appcast.xml); the source version below may be newer.
- Unless noted, this README describes the published app. `main` is **1.0.9, build 22**: when clipboard compatibility is enabled, eligible fields prefer the standard Edit → Paste menu. Command-V is used only when no menu action was issued and safety still permits it; ambiguous delivery is never automatically retried. Source changes are not a claim that the release is already downloadable.
- The [iPhone companion source](iPhone/README.md) has separate build and pairing instructions. No iPhone download is offered on the Mac download page. Development fixtures and local experiments are not release features.

## Your first dictation

1. Open **Settings…** from the Blaaa menu bar icon. In **Permissions & Diagnostics**, allow Microphone, Input Monitoring, and the text insertion permission. macOS calls the latter **Device Control and Data Access** on 27.0–27.2 and **Accessibility** on 27.3 or later.
2. In **Voice Models**, choose an Apple recognition language and prepare its model. Initial model downloads need internet access. Unsupported devices, languages, and unavailable models are reported rather than sent to a cloud recognizer.
3. After permission changes, reconnect key monitoring or restart Blaaa. Try the dedicated test field before another app.
4. Focus a text field, hold the left Option key, wait for the listening state, and speak. Release to finish. Blaaa checks the field and selection at release and again before insertion.
5. If insertion fails or cannot be confirmed, check the destination for delayed text before pasting once. Use **Copy Text** in **Settings → Dictation** if necessary.

Blaaa declines secure fields and targets it cannot identify safely. Some editors do not expose the accessibility information needed for insertion. Recording stops after two minutes. Final processing has a 15-second limit.

## Shortcuts and settings

| Action | Control |
| --- | --- |
| Dictate | Hold left Option by default. Choose left or right Option in Settings. |
| Dictate without the shortcut | Hold the recording button in Settings → Dictation. |
| Cancel dictation | Esc or Cancel in Dictation. |
| Open Settings | Menu bar → Settings…, or ⌘, while Blaaa is active. |
| Save a dictionary edit | ⌘S. Esc cancels the edit. |

The seven-dot indicator and live preview do not take focus from your editor. Reduce Motion disables the dot and particle animation. The app interface supports English and Korean. Change its language in **System Settings → General → Language & Region → Applications**. Interface language and recognition language are separate.

If a permission switch is enabled but Blaaa reports no access, use the permission diagnostics to check the running app path and actual access. After a signing change, remove the old Blaaa or OptionTalk entry in the relevant system permission page, then add the current app again.

## Local models and languages

Apple recognition uses SpeechAnalyzer with SpeechTranscriber, or the on-device DictationTranscriber for supported fallback languages. The app offers Korean and US English for Apple recognition. Availability depends on the device and installed Apple language assets.

Optional **Cohere Transcribe 2 Nano** uses a local Core ML model. Download the model with the setup command below, then enable Nano in Voice Models. Automatic multilingual recognition is the default, including Korean and English mixed speech. The optional Korean mode applies to both preview and final recognition. It is independent of Apple's language and may reduce English accuracy. Accuracy and latency depend on your audio.

When Nano is off or unavailable, Blaaa uses the selected Apple on-device language. The user dictionary stores preferred spellings and pronunciations on this Mac and applies them to final text from both engines. Recording a pronunciation requires a prepared Nano model. Review the suggested pronunciation before saving.

From a source checkout, download the pinned Nano model with:

```sh
./scripts/setup-nano-model.sh
```

The model goes to `~/Library/Application Support/Blaaa/Models/Cohere-Nano/q8`. Setup checks pinned SHA-256 hashes before activating a generation. To use a different directory, pass it to the script and set `BLAAA_NANO_MODEL_DIR` to the same path when launching the executable. Setup retains previous activated generations.

## Privacy, network, and clipboard

- Mac speech recognition runs locally. Blaaa does not save recordings or transcript history to disk or send Mac audio to a cloud recognition service. The latest transcript stays in memory for recovery and is cleared when a new dictation starts. Canceling clears the current text.
- Settings, the dictionary, installed models, and content-free diagnostic metadata are stored locally. Other apps can retain text you insert or paste.
- Model downloads, dependency downloads for source builds, and update checks use the internet. The optional Nano model comes from Hugging Face. Distribution builds use Sparkle for updates. Update preferences are available in the app.
- If you enable and pair the iPhone companion, it sends the final transcript to your Mac over the local network. Local Network permission is needed for that optional connection. See the [companion guide](iPhone/README.md).
- Direct accessibility insertion is the default. **Allow clipboard paste** for web compatibility is off by default. Enabling it permits a clipboard and ⌘V route for eligible fields. Blaaa restores borrowed clipboard contents only while it still owns the clipboard.
- Failed or unconfirmed insertion can leave the final corrected text on the clipboard for manual recovery when safety and clipboard ownership checks permit it, even with compatibility paste off. Newer clipboard copies take priority. **Copy Text** also changes the clipboard. Read the status before pasting, and check the destination to avoid duplicate text.

Insertion checks reduce mistakes but cannot make a transaction atomic across apps. A successful accessibility call alone does not prove the editor applied the text. Blaaa checks the result and does not automatically resend an unconfirmed insertion.

## Build and test from source

Use macOS 27 or later with Xcode 27 SDK and Swift 6.2 or later. The first build fetches pinned FluidAudio and Sparkle dependencies.

```sh
./scripts/build.sh
./scripts/test.sh
./scripts/run.sh --test-field
```

`./scripts/run.sh` launches the app without the dedicated test field. Open `Package.swift` in Xcode for development, but use the bundled app to check permissions. `./scripts/build.sh --app-path` reports its actual path, including workspaces that retain `build/OptionTalk.app`.

The build script uses an available signing identity and pins it locally. If several identities exist, select one with `OPTIONTALK_SIGN_IDENTITY=<certificate SHA-1>`. An explicit `OPTIONTALK_SIGN_IDENTITY=-` allows ad-hoc signing, which can require permission registration again after changes. These commands do not notarize or distribute the app.

Use `./scripts/build.sh --stage` while the app is running. After dictation ends, quit Blaaa from its menu and run `./scripts/run.sh` to apply a compatible staged bundle. The build script blocks replacement of a running app.

`./scripts/test.sh` runs Swift tests and isolated build and model setup tests. It covers shortcut and session state, target validation, clipboard recovery, and build safety. Real microphone, physical shortcut, and editor behavior still need manual checks. The [distribution guide](docs/mac-distribution.md) and [update guide](docs/mac-updates.md) cover maintainer workflows. Edit `Resources/Blaaa.svg` and export `Resources/Blaaa.png` before running `./scripts/generate-app-icon.sh` to update icons.

## Contributing and third-party notices

Use an issue or a focused PR. Include the app version, macOS version, editor, reproduction steps, and whether clipboard compatibility is enabled. Remove private text, audio, pairing codes, and credentials from reports.

Blaaa's own code is licensed under the [MIT License](LICENSE), copyright (c) 2026 psycoder-sup. This grant covers only Blaaa's own code. It does not grant rights to documentation, branding, artwork, third-party dependencies or notices, or separately downloaded model weights. Third-party materials retain their own terms and required notices.

See [bundled third-party notices](Resources/ThirdPartyNotices.txt) for FluidAudio 0.18.7, Sparkle 2.11.0, and their included attributions. The notice header identifies this source release; it is not a whole-repository license audit. The [download page](https://psycoder.dev/blaaa/) links release-specific notices. Nano uses the [Cohere model](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano) and a [pinned FluidInference Core ML conversion](https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml/tree/e7abe35295a4d6e7cea3d8c81655f7223f10b31f), whose model cards identify Apache-2.0 terms. Model weights are downloaded separately.
