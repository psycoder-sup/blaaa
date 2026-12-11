# Blaaa iPhone companion

Open `iPhone/BlaaaCompanion.xcodeproj` and select the **BlaaaCompanion** scheme. The iPhone target supports iOS 17 or later. Build the Mac receiver from this branch with the existing macOS toolchain.

## Try the companion

1. In the expanded Blaaa panel or the dedicated Mac test window, find **iPhone Companion** and click **Turn receiver on**. The Blaaa menu offers the same control. Keep the pairing code private and allow Local Network access if macOS prompts.
2. In the iPhone app, enter the code from the Mac and tap **Connect**. Both devices need to be on the same local network. Allow Local Network access on the iPhone.
3. Tap **Enable microphone and speech** on the iPhone. Pick a dictation language with on-device recognition available. The iPhone offers the preferred system language, Korean, and US English.
4. For automatic insertion, open Blaaa’s dedicated test field on the Mac and leave a caret there. Hold the iPhone button, speak, and lift. Keep the test field focused and its text and caret unchanged while speech recognition finishes. The iPhone shows the result and retains the latest transcript for **Copy**.
5. Click **Turn receiver off** in the same section when finished. It starts off on each launch, and turning it back on generates a new code. Leaving the iPhone app disconnects it, and the Mac’s current code can be entered again while that receiver stays enabled.

For third-party Mac editors, including native text fields and web editors, use **Copy** on the iPhone. Copy recovery also applies when the test field has a selected range, changes after release, or is unavailable. If the insertion receipt is lost, check the test field before pasting a second time. The iPhone clipboard copy is explicit, local-only, and expires after five minutes. Keyboard dictation on the Mac continues to use its own Accessibility and web compatibility settings.

## Run on a physical iPhone

In Xcode, sign in under **Settings → Apple Accounts**. In the **BlaaaCompanion** target’s **Signing & Capabilities** pane, enable **Automatically manage signing** and select your development team or Personal Team. Use a unique bundle identifier if Xcode reports a conflict with the development placeholder `local.optiontalk.iphone`. Connect and trust the iPhone, enable Developer Mode when prompted, choose it in Device Hub, then run the scheme. Xcode can register the iPhone and create the development profile after the team is selected. [Apple’s device build instructions](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices), [Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)

## Wire and insertion behavior

Regular builds use long-code pairing. Locally provisioned acceptance builds can opt into four-digit entry with the `BLAAA_LOCAL_ACCEPTANCE_PAIRING` compile condition and the same fresh 32-byte `BlaaaLocalPairing.seed` resource installed in both signed test app bundles. Keep the seed outside source control and use these bundles only for the matched local trial. The digits select an HMAC-SHA256-derived TLS key using that secret seed. A flagged build with no valid seed cannot pair.

- Bonjour advertises a service name derived from the current pairing code. The Mac displays a randomly generated 128-bit secret and keeps it in memory. Network.framework negotiates TLS 1.2 with the configured AES-GCM PSK cipher suite, checks the negotiated suite, and disables resumption and tickets. Bonjour discovery alone grants no trust. Only one authenticated iPhone is accepted at a time. [Apple’s peer-to-peer sample](https://developer.apple.com/documentation/network/building-a-custom-peer-to-peer-protocol), [Local Network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)
- The iPhone records only on a local foreground hold. Capture stops before the release message is enqueued. Recognition uses Apple Speech with `supportsOnDeviceRecognition` checked and `requiresOnDeviceRecognition` set. The wire carries control messages and, after the Mac acknowledges a captured caret, the final single-line transcript. Pairing codes, dictation, and audio are kept out of logs. The latest completed transcript stays in iPhone memory until replaced or the app terminates. [On-device Speech support](https://developer.apple.com/documentation/speech/sfspeechrecognizer/supportsondevicerecognition), [Local-only recognition request](https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/requiresondevicerecognition)
- Each release expires after 12 seconds and can be consumed once. Blaaa’s dedicated test editor checks its original focus, exact text, and empty selection, then inserts at that caret in the same synchronous main-actor operation. Secure Input, manual Blaaa dictation, disconnect, and sleep also prevent a pending insertion. Third-party Accessibility APIs do not offer this conditional operation, so the companion declines those releases before the iPhone sends the final transcript. The companion sends no keystrokes or paste events and never submits a form or message.

## Validation commands

```sh
./scripts/test.sh
xcodebuild -project iPhone/BlaaaCompanion.xcodeproj -scheme BlaaaCompanion \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build/iphone/simulator \
  CODE_SIGNING_ALLOWED=NO build
./scripts/build.sh --stage
build/pending/Blaaa.app/Contents/MacOS/OptionTalk --companion-controls-fixture
./scripts/test-insertion-fixture.sh companion-native
./scripts/test-insertion-fixture.sh companion-secure
./scripts/test-insertion-fixture.sh companion-web
```

The staged Mac build stays in this checkout’s `build/pending` directory. The project tests exercise the dedicated test editor in process. The companion insertion fixtures use hidden synthetic native and WebKit controls, loopback TLS, and a fixed transcript. The visible controls fixture requires a logged-in Mac desktop and an Accessibility grant. The simulator can validate the app and its presentation. A signed physical iPhone is the test for live microphone capture, on-device language availability, and Bonjour under the phone’s actual network conditions.
