# Blaaa

기본 **왼쪽 Option(⌥)** 을 누른 동안 말하고 놓으면, 놓는 순간의 입력 커서에 최종 문장을 넣는 macOS 네이티브 앱입니다. 설정에서 왼쪽/오른쪽 Option을 선택할 수 있습니다. 받아쓰기 중에는 입력 앱의 포커스를 유지하는 SwiftUI + AppKit 표시기가 나타납니다.

앱 화면은 macOS의 언어 환경설정에 따라 한국어 또는 영어로 표시됩니다. Blaaa만 바꾸려면 **시스템 설정 → 일반 → 언어 및 지역 → 응용 프로그램**에서 Blaaa의 언어를 선택하세요. 사용할 수 있는 언어가 없으면 영어로 표시됩니다. Apple 받아쓰기 언어는 Blaaa의 **음성 모델**에서 별도로 지정합니다.

## 빌드 / 실행

**macOS 27 이상, Xcode 27 SDK / Swift 6.2 이상**이 필요합니다. 첫 빌드에서 Swift Package Manager가 FluidAudio를 받습니다.

```sh
./scripts/build.sh
./scripts/test.sh
./scripts/run.sh
# 전용 입력 창으로 시작
./scripts/run.sh --test-field
```

새로 빌드하면 `build/Blaaa.app`이 생성됩니다. 기존 `build/OptionTalk.app`이 있는 작업 폴더에서는 권한을 받은 경로를 유지한 채 Blaaa로 업데이트합니다. 실제 번들 경로는 `./scripts/build.sh --app-path`로 확인할 수 있습니다. Xcode에서는 `Package.swift`를 열 수 있지만 권한 확인과 실사용은 번들 앱으로 실행하세요. 빌드는 기존 코드 서명 인증서가 하나이면 이를 사용하고 `build/.signing-identity`에 고정합니다. 여러 인증서가 있으면 `OPTIONTALK_SIGN_IDENTITY=<인증서 SHA-1>`을 지정하세요. 배포·공증하지 않습니다. 앱 실행 중 번들 교체는 차단하고, 내용이 같으면 기존 서명을 보존합니다. 인증서가 없으면 명시적으로 `OPTIONTALK_SIGN_IDENTITY=-`를 쓸 수 있지만 변경된 ad-hoc 빌드는 권한 재등록이 필요합니다.

실행 중에 업데이트를 준비하려면 `./scripts/build.sh --stage`를 사용하세요. 받아쓰기가 끝난 뒤 메뉴 막대에서 앱을 종료하고 `./scripts/run.sh`를 실행하면, 기존 앱과 서명 요구 사항이 일치하는 준비본이 적용됩니다. 번들 식별자와 저장된 설정은 기존 설치와 같습니다.

앱 아이콘을 수정할 때는 `Resources/Blaaa.svg`를 편집하고, 테두리 없이 정사각형 전체를 채운 1024 × 1024 PNG를 `Resources/Blaaa.png`로 내보내세요. `./scripts/generate-app-icon.sh`를 실행하면 이 PNG로부터 번들에 넣을 `Resources/Blaaa.icns`가 생성됩니다.

웹사이트용 Mac DMG는 [Mac 배포 절차](docs/mac-distribution.md)를 따릅니다.

## 처음 사용

1. 메뉴 막대의 Blaaa 아이콘에서 **설정…**을 선택합니다. Blaaa가 활성 상태일 때는 **⌘,**로 열 수 있습니다. **권한 및 진단**에서 **마이크**, **기기 제어 및 데이터 접근**(일부 macOS 버전에서는 **손쉬운 사용**), **입력 모니터링**을 허용합니다. 거부한 마이크 권한은 시스템 설정 → 개인정보 보호 및 보안 → 마이크에서 변경하세요.
2. **모델 준비**를 눌러 선택 언어 모델을 설치합니다. 최초 Apple 모델 다운로드는 네트워크를 사용하지만 음성 인식은 기기 안에서만 실행합니다. 지원하지 않는 기기·언어·모델 상태는 명시적으로 표시하며 서버 서비스로 전환하지 않습니다.
3. 권한 변경 후 **키 감시 다시 연결** 또는 앱 재실행. **전용 테스트 필드**에서 먼저 사용하세요.
4. 선택한 Option (기본 왼쪽) 또는 **받아쓰기**의 녹음 버튼을 누른 채 말합니다. ‘듣고 있어요’부터 녹음되며, 누르는 동안 앱이나 커서를 옮겨도 계속 녹음합니다. 놓는 순간의 입력란과 선택 범위를 확인한 뒤 최종 처리합니다. 이후 입력 대상이 바뀌었거나 안전하게 확인할 수 없으면 **받아쓰기**의 **텍스트 복사**로 결과를 가져갈 수 있습니다. **Esc** 또는 **받아쓰기**의 **취소**로 받아쓰기를 취소합니다.

받아쓰기를 시작하면 일곱 점이 있는 **Blaaa 칩**이 나타나고, 처리가 끝나면 사라집니다. 설정의 **받아쓰기**에서 상태와 마지막 전사를 확인하고 **여기를 누른 채 말하기** 버튼으로 녹음할 수 있습니다. **권한 및 진단**에서 **권한 진단**을 열면 실제 Option 이벤트 수신 측·횟수·시각을 확인할 수 있습니다. 로컬 단계 기록은 `build/diagnostics/events.log`에 남고 전사 내용·오디오는 기록하지 않습니다.

Apple 인식 경로에서는 SpeechAnalyzer / SpeechTranscriber를 우선 사용하며 언어가 미지원이면 온디바이스 전용 DictationTranscriber를 사용합니다. 마이크 권한이 필요합니다.

앱을 시작하거나 인식 언어를 바꾸면 선택된 언어의 설치된 모델을 미리 불러옵니다. 준비 상태는 설정의 **음성 모델**에서 확인할 수 있으며, 첫 받아쓰기가 준비된 분석기를 한 번 사용합니다. 다음 받아쓰기는 새 분석기를 만들고 Apple Speech의 프로세스 수명 모델 캐시를 사용합니다.

### 스위치는 켜져 있는데 권한이 없다고 표시될 때

‘권한 진단’에서 실제 `AXIsProcessTrusted()` 결과와 실행 앱 경로를 확인하세요. 권한은 앱을 연 채 계속 갱신하며 ‘지금 권한 확인’으로도 확인할 수 있습니다. 설정의 파란 스위치와 실제 API 결과는 오래된 서명 등록이 있으면 다를 수 있습니다.

서명이 바뀐 경우 시스템 설정의 해당 권한 페이지에서 **Blaaa 항목**(업데이트 전에는 **OptionTalk**)을 제거한 뒤, `./scripts/build.sh --app-path`가 표시하는 앱을 다시 추가하고 허용하세요. 단순 껐다 켜기는 오래된 서명 요구 사항을 바꾸지 못할 수 있습니다. 이후 앱의 ‘지금 권한 확인’에서 true인지 확인합니다.

## 안전한 입력

- 놓는 순간의 앱 PID, AX 요소·창, 텍스트 값·UTF-16 선택 범위를 보관하고 삽입 직전 다시 확인합니다. AX 알림, 앱 전환 알림, 입력 이벤트와 주기적 검사로 변경을 감시합니다. 비밀번호·Secure Input·확인 불가능한 필드는 거부합니다.
- 기본은 AX 선택 텍스트 직접 교체입니다. AX 성공 응답 후 실제 필드 값을 읽어 반영된 것을 확인해야 완료로 표시합니다. 확인하지 못하면 자동 재시도하지 않고 설정의 **받아쓰기**에서 텍스트를 복사하도록 안내합니다. 필드가 필요한 AX 정보를 노출하지 않으면 자동 입력할 수 없습니다. ‘어떤 앱이나’라는 사용 목적에는 이 macOS 접근성 지원 한계가 있습니다.
- **웹 입력 호환 · 클립보드 붙여넣기 허용**은 기본 꺼짐입니다. 켜면 확인된 웹 입력란은 처음부터 대상 프로세스에 Cmd+V를 보내고, 다른 입력란은 직접 쓰기를 지원하지 않을 때 이 경로를 사용합니다. 직접 쓰기를 이미 요청했다면 응답과 관계없이 같은 전사를 재전송하지 않습니다. 400ms 뒤 클립보드가 그대로일 때만 기존 내용을 복원하며, 같은 필드에서 결과 값을 읽어 완료를 확인합니다.
- AX 직접 입력도 다른 프로세스와 원자적 트랜잭션을 제공하지 않습니다. 특히 대체 붙여넣기는 제출 직후 대상 앱 내부에서 포커스를 바꾸는 극단적 경합을 완전히 증명할 수 없습니다. 엄격한 안전성이 필요한 경우 기본 직접 입력만 사용하세요.
- 처리 중 반복 누름은 무시합니다. 준비 전에 놓으면 취소하며 이전 세션 콜백은 무시합니다. 녹음은 최대 2분, 최종 처리는 15초 제한. 음성·전사 내용을 디스크나 서버에 저장하지 않습니다. 삽입에 실패하면 최종 텍스트가 설정의 **받아쓰기**에 남아 ‘텍스트 복사’로 가져올 수 있습니다. 명시적으로 취소하면 진행 중인 텍스트를 지웁니다.

## 사용자 사전

메뉴 막대나 설정의 **사용자 사전**을 열어 원하는 표기와 발음을 등록하세요. 한 항목에 발음을 여러 개 추가할 수 있습니다. `⌘S`로 저장하고 `Esc`로 편집을 취소할 수 있습니다. **발음 녹음**은 마이크 권한과 준비된 Cohere Nano 모델이 필요합니다. 녹음을 끝내면 제안된 발음을 수정하고 확인한 뒤 저장할 수 있습니다.

사전은 이 Mac에 저장되며 Nano와 Apple 온디바이스 받아쓰기의 최종 입력과 복사에 적용됩니다. 발음은 대소문자를 구분하여 단어 단위로 일치시키고, 인식한 한국어 조사는 그대로 붙입니다. 설정의 **받아쓰기**에서 적용된 표기와 원문을 확인하고, **사전에 추가**를 눌러 원문 일부를 발음으로 선택할 수 있습니다.

## 검증

`./scripts/test.sh`는 Swift 테스트와 격리된 빌드 안전성 테스트를 실행합니다. 키 선택·동시 누름, 상태 조회 오탐 방지, 반복·빠른 해제·취소·오래된 콜백, 부분/최종 문장 처리, 포커스·보안 필드·범위 변경 차단, 클립보드 복구 정책, 서명 실패 시 앱 보존과 준비본 적용을 검증합니다.

전용 테스트 창의 **앱의 실제 AX 입력 경로 검사 · 녹음 없음**은 프로덕션 캡처·삽입 코드와 필드 읽기를 검사합니다. ‘권한 진단’의 **키 처리 자체 검사**는 시스템에 키를 전송하거나 녹음하지 않습니다. 별도 AppKit/WebKit 테스트 앱에서 웹 입력을 확인하려면 빌드한 뒤 `./scripts/test-insertion-fixture.sh web-rich paste`를 실행하세요. `./scripts/test-speech-fixture.sh`는 정상 실행 중인 앱을 종료한 상태에서 설치된 한국어 Speech 모델과 Yuna 합성 음성으로 연속 세션 및 오디오 준비를 검사합니다. 실제 마이크, 물리 키 입력, 대상 앱에서의 반영은 전용 테스트 필드부터 수동으로 확인하세요.

`./scripts/test-insertion-fixture.sh session-web recreate`는 실제 WebKit 입력란을 받아쓰기 도중 다시 만들고, 놓는 순간의 입력란에 한 번만 붙여넣는지 확인합니다. `session-native`로 AppKit 입력란을 검사할 수 있습니다. 시나리오는 `normal`, `recreate`, `move`, `after-focus`, `after-move`, `after-value`, `cancel`이며, `button-` 접두사를 붙이면 녹음 버튼 경로를 사용합니다. 이 검사는 테스트용 인식 결과를 사용하며 마이크를 사용하지 않습니다.

API 근거: [SpeechAnalyzer](https://developer.apple.com/documentation/speech/speechanalyzer), [SpeechTranscriber](https://developer.apple.com/documentation/speech/speechtranscriber), [DictationTranscriber](https://developer.apple.com/documentation/speech/dictationtranscriber), [AssetInventory](https://developer.apple.com/documentation/speech/assetinventory), [AVAudioEngine](https://developer.apple.com/documentation/avfaudio/avaudioengine), [CGEvent tap](https://developer.apple.com/documentation/coregraphics/cgevent/tapcreate(tap:place:options:eventsofinterest:callback:userinfo:)). 설치 SDK 인터페이스와 함께 확인했습니다.

### Cohere Nano on Mac

On Apple Silicon, Blaaa can use Cohere Transcribe 2 Nano for automatic Korean and English recognition, including mixed phrases. While recording, revisable text fits above the stationary seven-dot indicator and keeps three rolling lines. On release, Blaaa decodes the full recording and checks the release-time caret before inserting the final text once. Reduce Motion turns off the dot and particle animation. The indicator hides when dictation ends. Open **설정…** from the menu bar, or press **⌘,** when Blaaa is active, for settings and the last transcript. The start sound plays on outputs macOS identifies as headphones. The stop sound plays after capture ends, subject to system mute and interface sound settings.

Download the local Core ML weights once, then build. The setup script downloads about 555 MB to `~/Library/Application Support/Blaaa/Models/Cohere-Nano/q8` by default. Pass a directory to the script and set `BLAAA_NANO_MODEL_DIR` to the same path when launching the executable to use a separate model location.

```sh
./scripts/setup-nano-model.sh
./scripts/build.sh --stage
```

The staged bundle is at `build/pending/Blaaa.app`. If a signing identity is unavailable, set `OPTIONTALK_SIGN_IDENTITY=-` for an ad-hoc build. macOS permissions depend on the bundle signature and path. To run with custom weights, use `BLAAA_NANO_MODEL_DIR=/path/to/q8 build/pending/Blaaa.app/Contents/MacOS/OptionTalk`.

Rerun setup to repair the model. Setup verifies the pinned files before switching `current` to the new generation. Existing installs with model files directly in the chosen directory still work. Setup keeps earlier published generations so a reader that already opened one can finish safely. If publication fails, setup removes its unpublished files. A forced kill or power loss can leave files behind if setup cannot run its exit handler.

Turning on **Cohere Nano 사용** loads Nano in the background. The Mac uses the selected Apple on-device language until Nano is ready and whenever Nano is off. Turning Nano off releases the cached runtime. Setup and the first dependency build need internet access. Speech recognition runs locally. This uses [Cohere's Apache 2.0 Nano model](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano), the [pinned FluidInference Core ML conversion](https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml/tree/e7abe35295a4d6e7cea3d8c81655f7223f10b31f), and [FluidAudio 0.18.7](https://github.com/FluidInference/FluidAudio/tree/v0.18.7).

The decode-only Nano fixture accepts synthetic WAV files and uses the staged app without microphone access or editor writes. Set `BLAAA_NANO_MODEL_DIR` to an isolated model directory and use a staged copy outside the regular install. For the quiet-speech regression, supply `quiet.wav` with “안녕하세요. 오늘 회의를 시작합니다.” attenuated to a peak of 0.0029 full scale, and `empty.wav` with digital silence.

```sh
"$staged_app/Contents/MacOS/OptionTalk" --nano-fixture 0 "$scratch/report" \
  "$scratch/ko.wav" "$scratch/quiet.wav" "$scratch/empty.wav"
```

Nano language: Settings → Voice Models → Nano recognition language offers Automatic (multilingual, default) or Korean. Korean may reduce wrong-language output on short Korean clips, but may reduce English accuracy; it does not guarantee correct transcription. The choice is saved independently of Apple recognition language and captured when each Nano session is created, for both preview and final recognition. No extra inference or model is used.

한국어 고정: 메뉴 막대 Blaaa → 설정… → 음성 모델 → Nano 인식 언어에서 선택합니다. 기본값은 다국어 자동 감지이며 Apple 인식 언어와 별개입니다. 한국어 고정에서는 영어 인식이 덜 정확할 수 있고, 선택은 다음 Nano 세션부터 미리보기와 최종 결과에 함께 적용됩니다.
