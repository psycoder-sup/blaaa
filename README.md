# OptionTalk

기본 **왼쪽 Option(⌥)** 을 누른 동안 말하고 놓으면, 시작할 때의 입력 커서에 최종 문장을 넣는 macOS 네이티브 앱입니다. 설정에서 왼쪽/오른쪽 Option을 선택할 수 있습니다. 기본 한국어, 설정에서 English 선택. SwiftUI + AppKit 비활성 플로팅 패널로 입력 앱의 포커스를 유지합니다.

## 빌드 / 실행

**macOS 27 이상, Xcode 27 SDK / Swift 6**가 필요합니다. 외부 패키지 의존성은 없습니다.

```sh
./scripts/build.sh
./scripts/test.sh
./scripts/run.sh
# 전용 입력 창으로 시작
./scripts/run.sh --test-field
```

결과: `build/OptionTalk.app`. Xcode에서는 `Package.swift`를 열 수 있지만 권한 확인과 실사용은 번들 앱으로 실행하세요. 빌드는 기존 코드 서명 인증서가 하나이면 이를 사용하고 `build/.signing-identity`에 고정합니다. 여러 인증서가 있으면 `OPTIONTALK_SIGN_IDENTITY=<인증서 SHA-1>`을 지정하세요. 배포·공증하지 않습니다. 앱 실행 중 번들 교체는 차단하고, 내용이 같으면 기존 서명을 보존합니다. 인증서가 없으면 명시적으로 `OPTIONTALK_SIGN_IDENTITY=-`를 쓸 수 있지만 변경된 ad-hoc 빌드는 권한 재등록이 필요합니다.

## 처음 사용

1. 패널 설정에서 **마이크**, **Device Control and Data Access** (일부 macOS 버전에서는 Accessibility), **입력 모니터링**을 허용합니다. 거부한 마이크 권한은 시스템 설정 → 개인정보 보호 및 보안 → 마이크에서 변경하세요.
2. **모델 준비**를 눌러 선택 언어 모델을 설치합니다. 최초 Apple 모델 다운로드는 네트워크를 사용하지만 음성 인식은 기기 안에서만 실행합니다. 지원하지 않는 기기·언어·모델 상태는 명시적으로 표시하며 서버 서비스로 전환하지 않습니다.
3. 권한 변경 후 **키 감시 다시 연결** 또는 앱 재실행. **전용 테스트 필드**에서 먼저 사용하세요.
4. 대상 텍스트 필드에 커서를 놓고 선택한 Option (기본 왼쪽)을 누른 채 말합니다. ‘듣고 있어요’부터 녹음됩니다. 놓으면 최종 처리 후 입력합니다. **Esc**, 다른 키 입력, 마우스 입력, 앱·필드·선택 범위 변경은 취소합니다. 준비 도중 놓은 경우·권한·입력 대상·오디오 오류는 구체적인 이유를 표시하며 ‘권한 진단’에 최근 세션 단계가 남습니다.

화면의 **여기를 누른 채 말하기** 버튼도 사용할 수 있습니다. 원래 입력 커서를 유지하는 대체 트리거입니다. 화면에는 실제 Option 이벤트 수신 측·횟수·시각이 표시되며, 선택하지 않은 쪽을 누르면 안내합니다. 로컬 단계 기록은 `build/diagnostics/events.log`에 남고 전사 내용·오디오는 기록하지 않습니다.

SpeechAnalyzer / SpeechTranscriber를 우선 사용하며 언어가 미지원이면 온디바이스 전용 DictationTranscriber를 명시해 사용합니다. 이 경로는 서버 음성 인식 권한을 요청하지 않습니다. 마이크 권한은 필요합니다. 이전 SFSpeechRecognizer 원격 경로는 없습니다.

앱을 시작하거나 인식 언어를 바꾸면 선택된 언어의 설치된 모델을 미리 불러옵니다. 준비 중에는 패널에서 상태를 확인할 수 있으며, 첫 받아쓰기가 준비된 분석기를 한 번 사용합니다. 다음 받아쓰기는 새 분석기를 만들고 Apple Speech의 프로세스 수명 모델 캐시를 사용합니다.

### 스위치는 켜져 있는데 권한이 없다고 표시될 때

‘권한 진단’에서 실제 `AXIsProcessTrusted()` 결과와 실행 앱 경로를 확인하세요. 권한은 앱을 연 채 계속 갱신하며 ‘지금 권한 확인’으로도 확인할 수 있습니다. 설정의 파란 스위치와 실제 API 결과는 오래된 서명 등록이 있으면 다를 수 있습니다.

서명이 바뀐 경우 시스템 설정의 해당 권한 페이지에서 **OptionTalk 항목만 제거**한 뒤, `build/OptionTalk.app`를 다시 추가하고 허용하세요. 단순 껐다 켜기는 오래된 서명 요구 사항을 바꾸지 못할 수 있습니다. 이후 앱의 ‘지금 권한 확인’에서 true인지 확인합니다.

## 안전한 입력

- 시작 앱 PID, AX 요소·창, 텍스트 값·UTF-16 선택 범위를 보관하고 삽입 직전 다시 확인합니다. AX 알림, 앱 전환 알림, 입력 이벤트와 주기적 검사로 변경을 감시합니다. 비밀번호·Secure Input·확인 불가능한 필드는 거부합니다.
- 기본은 AX 선택 텍스트 직접 교체입니다. AX 성공 응답 후 실제 필드 값을 읽어 반영된 것을 확인해야 완료로 표시합니다. 확인하지 못하면 자동 재시도하지 않고 패널의 텍스트를 복사하도록 안내합니다. 필드가 필요한 AX 정보를 노출하지 않으면 자동 입력할 수 없습니다. ‘어떤 앱이나’라는 사용 목적에는 이 macOS 접근성 지원 한계가 있습니다.
- **웹 입력 호환 · 클립보드 붙여넣기 허용**은 기본 꺼짐입니다. 켜면 확인된 웹 입력란은 처음부터 대상 프로세스에 Cmd+V를 보내고, 다른 입력란은 직접 쓰기를 지원하지 않을 때 이 경로를 사용합니다. 직접 쓰기를 이미 요청했다면 응답과 관계없이 같은 전사를 재전송하지 않습니다. 400ms 뒤 클립보드가 그대로일 때만 기존 내용을 복원하며, 같은 필드에서 결과 값을 읽어 완료를 확인합니다.
- AX 직접 입력도 다른 프로세스와 원자적 트랜잭션을 제공하지 않습니다. 특히 대체 붙여넣기는 제출 직후 대상 앱 내부에서 포커스를 바꾸는 극단적 경합을 완전히 증명할 수 없습니다. 엄격한 안전성이 필요한 경우 기본 직접 입력만 사용하세요.
- 처리 중 반복 누름은 무시합니다. 준비 전에 놓으면 취소하며 이전 세션 콜백은 무시합니다. 녹음은 최대 2분, 최종 처리는 15초 제한. 음성·전사 내용을 디스크나 서버에 저장하지 않습니다. 취소 시 보이는 부분 텍스트는 패널에 남고 ‘텍스트 복사’로 명시적으로 복사할 수 있습니다.

## 검증

`./scripts/test.sh`는 Swift 테스트와 격리된 빌드 안전성 테스트를 실행합니다. 키 선택·동시 누름, 상태 조회 오탐 방지, 반복·빠른 해제·취소·오래된 콜백, 부분/최종 문장 처리, 포커스·보안 필드·범위 변경 차단, 클립보드 복구 정책, 서명 실패 시 앱 보존과 준비본 적용을 검증합니다.

전용 테스트 창의 **앱의 실제 AX 입력 경로 검사 · 녹음 없음**은 프로덕션 캡처·삽입 코드와 필드 읽기를 검사합니다. ‘권한 진단’의 **키 처리 자체 검사**는 시스템에 키를 전송하거나 녹음하지 않습니다. 별도 AppKit/WebKit 테스트 앱에서 웹 입력을 확인하려면 빌드한 뒤 `./scripts/test-insertion-fixture.sh web-rich paste`를 실행하세요. `./scripts/test-speech-fixture.sh`는 정상 실행 중인 앱을 종료한 상태에서 설치된 한국어 Speech 모델과 Yuna 합성 음성으로 연속 세션 및 오디오 준비를 검사합니다. 실제 마이크, 물리 키 입력, 대상 앱에서의 반영은 전용 테스트 필드부터 수동으로 확인하세요.

### 한국어 음성 모델 비교

별도의 디버그 앱에서 SpeechTranscriber와 DictationTranscriber를 선택하거나, 같은 파일로 SpeechTranscriber → DictationTranscriber(힌트 끔) → DictationTranscriber(힌트 켬)을 연속 실행할 수 있습니다. 앱은 마이크 또는 전역 키를 감시하거나 다른 앱에 입력하지 않습니다. 번들 ID는 `local.optiontalk.mac.speech-debug`이며 일반 OptionTalk와 함께 실행할 수 있습니다.

```sh
./scripts/build-speech-comparison.sh
open build/speech-comparison/OptionTalkSpeechDebug.app

# 같은 번들의 합성 음성을 사용해 세 가지 결과를 터미널에 출력
build/speech-comparison/OptionTalkSpeechDebug.app/Contents/MacOS/OptionTalkDebug --speech-comparison
```

앱에서 **번들 샘플 선택**을 눌러 `KoreanComparison.aiff`를 선택하세요. **선택 모델 실행**은 선택한 모드의 전사를 보여 주고, **세 가지 비교**는 같은 파일에 대한 세 모드의 전사, 기준 단어 점수, 시간을 차례로 보여 줍니다. DictationTranscriber의 기본 힌트는 파일의 이름과 고유명사이며, 쉼표로 구분한 짧은 단어나 구절로 바꿀 수 있습니다. [Apple AnalysisContext 문서](https://developer.apple.com/documentation/speech/analysiscontext/contextualstrings)

빌드에는 macOS의 Yuna 음성이 필요합니다. 재현용 문장은 [KoreanComparison.txt](Tests/SpeechComparison/KoreanComparison.txt)에 있습니다. 모델이 설치되지 않았으면 앱의 **선택 모델 설치** 버튼 또는 CLI의 `--speech-comparison --install-models`로 Apple에서 내려받을 수 있습니다. 기기나 언어가 미지원이면 해당 모델에 오류를 표시합니다.

번들과 샘플은 현재 작업 트리의 무시된 `build/` 폴더에 생성됩니다. 작업 트리를 삭제하거나 빌드 출력을 정리하면 소스에서 다시 빌드하세요. 선택한 파일과 힌트, 화면 전사는 앱을 닫을 때 사라집니다.

각 실행은 새 모듈과 분석기를 준비한 후 같은 파일의 PCM 버퍼를 가능한 속도로 전달합니다. 첫 결과 시간은 첫 버퍼 전달 직전부터 비어 있지 않은 첫 전사(부분 또는 최종)를 받을 때까지, 최종 시간은 같은 시작점부터 최종 전사가 처리될 때까지입니다. 파일 재생 시간이나 모델 설치·사전 로딩 시간은 비교 지표에 포함되지 않습니다. 항목별 점수는 공백과 구두점 제거 후 전사에 나타난 기준 문자열 수입니다. 합성 음성 한 개의 결과이며 실행 순서와 시스템 모델 캐시가 시간에 영향을 줄 수 있습니다.

API 근거: [SpeechAnalyzer](https://developer.apple.com/documentation/speech/speechanalyzer), [SpeechTranscriber](https://developer.apple.com/documentation/speech/speechtranscriber), [DictationTranscriber](https://developer.apple.com/documentation/speech/dictationtranscriber), [AssetInventory](https://developer.apple.com/documentation/speech/assetinventory), [AVAudioEngine](https://developer.apple.com/documentation/avfaudio/avaudioengine), [CGEvent tap](https://developer.apple.com/documentation/coregraphics/cgevent/tapcreate(tap:place:options:eventsofinterest:callback:userinfo:)). 설치 SDK 인터페이스와 함께 확인했습니다.
