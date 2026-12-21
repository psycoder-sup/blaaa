# Blaaa iPhone companion

Open `iPhone/BlaaaCompanion.xcodeproj` and select the **BlaaaCompanion** scheme. The iPhone target supports iOS 17 or later. Build the Mac receiver from this branch with the existing macOS toolchain.

## Try the companion

1. In the expanded Blaaa panel or the dedicated Mac test window, find **iPhone Companion** and click **Turn receiver on**. The Blaaa menu offers the same control. Keep the pairing code private and allow Local Network access if macOS prompts.
2. Open **Settings** in Blaaa on iPhone, enter the code from the Mac, and tap **Connect**. Enable **Remember This Mac** before connecting if you want Blaaa to reconnect without a code. Both devices need to be on the same local network. Allow Local Network access on the iPhone and tap **Connect** again if the permission prompt interrupted pairing.
3. Pick an on-device dictation language in **Settings**, then return to the home screen and tap the microphone to enable microphone and speech access. The iPhone offers the preferred system language, Korean, and US English. If you denied permission previously, use **Open iOS Settings** from Blaaa’s **Settings**.
4. Leave a text caret in a Mac app. Hold the iPhone microphone button, speak, and lift. With VoiceOver, double-tap the button to start and double-tap again to finish. A light haptic confirms that recording started on supported devices. Keep the Mac field focused and its text and caret unchanged while speech recognition finishes. Blaaa inserts directly in its dedicated test field and uses one compatibility paste in eligible external editors. If it reports **Copied to Mac clipboard**, choose the destination and paste on the Mac.
5. Click **Turn receiver off** in the same section when finished. The receiver starts off on every Mac launch, and turning it back on generates a new pairing code.

## Reconnect and forget

With a remembered Mac, Blaaa shows its name in **Settings** and tries to reconnect for up to 18 seconds when Blaaa enters the foreground. The Mac receiver must already be enabled. After an unavailable connection, tap **Reconnect** in **Settings** to try again. **Disconnect** cancels the connection and suppresses automatic reconnect until the app goes into the background, or you can tap **Reconnect** yourself. Leaving the active app or locking the iPhone closes its connection and cancels unfinished recording. Pairing without **Remember This Mac** requires the current code for the next connection.

Use **Forget Device** on either device to remove its local authorization. When the enrolled pair is connected, Blaaa requests revocation on the authenticated channel and confirms it when the other side acknowledges. If the iPhone forgets while offline or revocation is interrupted, the old entry can remain on the Mac. Use **Forget Device** on the Mac even with the receiver off, or enroll again explicitly with a new pairing code to replace the old credential. If the Mac forgets while the iPhone is offline, the iPhone can still show the old entry, but the removed credential cannot connect. Forget that entry on the iPhone before enrolling again.

External paste needs macOS Accessibility and permission to post events. Use Blaaa’s permission diagnostics if an ordinary text field remains unavailable. Secure fields and unidentified targets are declined. Compatible peers can use the Mac clipboard after a confirmed no-paste outcome if the field is safe and the clipboard is still unchanged since release. **Settings → Last transcript → Copy** copies locally on the iPhone and expires after five minutes. If the phone reports that insertion couldn’t be confirmed, check the Mac field before pasting. Keyboard dictation on the Mac continues to use its own web compatibility setting.

## Volume Down

Volume Down keeps its normal iOS behavior. Apple’s hardware capture API provides press, release, and cancellation events only while an app actively uses the camera. iOS has no documented public audio-only API for those Volume Down events. [Apple’s hardware capture API](https://developer.apple.com/documentation/avkit/avcaptureeventinteraction)

## Run on a physical iPhone

In Xcode, sign in under **Settings → Apple Accounts**. In the **BlaaaCompanion** target’s **Signing & Capabilities** pane, enable **Automatically manage signing** and select your development team or Personal Team. Use a unique bundle identifier if Xcode reports a conflict with the development placeholder `local.optiontalk.iphone`. Connect and trust the iPhone, enable Developer Mode when prompted, choose it in Device Hub, then run the scheme. Xcode can register the iPhone and create the development profile after the team is selected. [Apple’s device build instructions](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices), [Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)

## Wire and insertion behavior

Regular builds use long-code pairing. Locally provisioned acceptance builds can opt into four-digit entry with the `BLAAA_LOCAL_ACCEPTANCE_PAIRING` compile condition and the same fresh 32-byte `BlaaaLocalPairing.seed` resource installed in both signed test app bundles. Keep the seed outside source control and use these bundles only for the matched local trial. The digits select an HMAC-SHA256-derived TLS key using that secret seed. A flagged build with no valid seed cannot pair.

- Bonjour advertises a service name derived from the current pairing code. The Mac displays a randomly generated 128-bit secret and keeps it in memory. Network.framework negotiates TLS 1.2 with the configured AES-GCM PSK cipher suite, checks the negotiated suite, and disables resumption and tickets. Bonjour discovery alone grants no trust. Only one authenticated iPhone is accepted at a time. [Apple’s peer-to-peer sample](https://developer.apple.com/documentation/network/building-a-custom-peer-to-peer-protocol), [Local Network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)
- Remembering uses one credential per enrolled pair and replaces the previous entry on explicit enrollment. The Mac generates a fresh 256-bit TLS secret during authenticated code pairing. The devices store it in Keychain. iOS uses a non-synchronizing, unlocked-only, device-only item. The independently signed Mac build uses the local file-based user Keychain and its application ACL, without iCloud synchronization. Blaaa keeps the initial pairing code in memory only. Reconnect uses its own Bonjour label and TLS PSK identity, and the public label conveys no authorization.
- Recording requires a local foreground action. Capture stops before the release message is enqueued. Recognition uses Apple Speech with `supportsOnDeviceRecognition` checked and `requiresOnDeviceRecognition` set. The wire carries control messages and, after the Mac authorizes an available insertion or clipboard route, the final single-line transcript. Pairing codes, dictation, and audio are kept out of logs. The latest completed transcript stays in iPhone memory until replaced or the app terminates. [On-device Speech support](https://developer.apple.com/documentation/speech/sfspeechrecognizer/supportsondevicerecognition), [Local-only recognition request](https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/requiresondevicerecognition)
- Each release expires after 12 seconds and is consumed once by the current authenticated connection. Blaaa’s dedicated test editor validates its original focus, exact text, and collapsed caret and inserts in the same synchronous main-actor operation. New peers offer compatibility paste for external native and web editors that expose an editable AX role, window, exact value, and collapsed UTF-16 selection. Older peers continue the dedicated-editor handshake.
- External paste is best effort. Blaaa validates the process instance, focused window and element, text and caret again before posting one PID-targeted Command–V. It sends no Enter key. The target process can change its responder, selection or draft after preflight and before it consumes the event. Readback verifies the expected value when available. An issued paste with uncertain readback is never repeated or converted to a clipboard fallback.
- For an authorized release that did not post an event, a new Mac and iPhone can fall back to a local-only Mac clipboard copy if the current focus is identifiable and non-secure and there has been no intervening clipboard ownership change. The temporary paste snapshot restores the previous item representations only while Blaaa still sees its ownership. The system clipboard has no atomic compare-and-swap and clipboard readers can observe temporary content on this Mac. The companion does not persist or log the transcript.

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
./scripts/test-insertion-fixture.sh companion-paste-native
./scripts/test-insertion-fixture.sh companion-paste-web
./scripts/test-insertion-fixture.sh companion-paste-web-move
```

The staged Mac build stays in this checkout’s `build/pending` directory. The project tests exercise the dedicated test editor in process. The companion insertion fixtures use hidden synthetic native and WebKit controls, loopback TLS, and a fixed transcript. The compatibility paste fixtures bring a disposable native or WebKit field to the foreground and use the standard Mac clipboard transiently. They need a logged-in Mac desktop and a candidate with Accessibility and Post Event access. The hidden fixtures and isolated clipboard tests can run without bringing an editor forward. The simulator can validate the app and its presentation. A signed physical iPhone is the test for live microphone capture, on-device language availability, and Bonjour under the phone’s actual network conditions.

The remembered companion suite drives the iPhone connection lifecycle with injected discovery and real loopback TLS to the Mac receiver, and tests a separate Mac Keychain item. Physical verification uses the signed iPhone build on the same LAN. Pair once without remembering, then opt in and confirm the named Mac. Lock and unlock the phone, leave and reopen Blaaa, and relaunch it while the receiver is enabled. Repeat with the receiver off. Verify **Disconnect** and both online and offline **Forget Device** paths. Use the dedicated test field and the iPhone **Copy** button only with an owner-supplied test phrase.
