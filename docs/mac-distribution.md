# Blaaa Mac 배포

Apple Silicon Mac의 macOS 27.0 이상용 ZIP입니다. `Resources/Info.plist`의 버전이 `1.0.0 (1)`일 때 웹사이트 파일명은 `Blaaa-1.0.0-1-macos-arm64.zip`입니다. 지원 Mac은 [Apple 호환성 목록](https://support.apple.com/en-us/127255)에서 확인합니다.

## ZIP 만들기

Xcode 27 SDK가 설치된 Apple Silicon Mac에서 배포할 커밋을 체크아웃합니다. 스크립트는 Git HEAD의 추적 파일과 `Package.resolved`에 고정된 FluidAudio로 빌드합니다. 개발용 `scripts/build.sh`와 설치된 앱 경로는 배포에 사용하지 않습니다.

```sh
mkdir -p build/mac-release
./scripts/release-mac.sh candidate build/mac-release
```

`-local-test.zip`은 ad-hoc 서명과 압축 해제를 확인하는 로컬 검증용입니다.

```sh
BLAAA_DEVELOPER_ID=YOUR_DEVELOPER_ID_SHA1 ./scripts/release-mac.sh prepare build/mac-release
```

위 명령의 `YOUR_DEVELOPER_ID_SHA1`을 Developer ID Application 인증서의 실제 SHA-1로 바꿉니다. 서명에는 대응하는 키체인 개인 키가 필요합니다. 스크립트는 hardened runtime, 마이크 입력 entitlement, 보안 타임스탬프와 함께 서명한 `-notary-input.zip`을 만듭니다. [Apple의 웹 배포 패키징](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution), [오디오 입력 entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.device.audio-input)

별도로 승인된 공증 절차에서 `-notary-input.zip`을 제출합니다. Apple 공증 서비스 인증에는 App Store Connect API 키 또는 Apple 계정의 앱 암호 기반 인증이 필요합니다. 결과가 `Accepted`이고 로그를 확인한 뒤, 본인이 생성해서 보관한 동일 ZIP을 넘깁니다. 최종화는 ZIP을 풀고 앱에 티켓을 붙인 다음 새 ZIP을 만듭니다. 스크립트는 최종 ZIP을 다시 풀어 서명, 스테이플된 티켓, Gatekeeper 배포 검사를 통과한 뒤 파일과 SHA-256을 출력합니다. [Apple 공증 절차](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow/)

```sh
./scripts/release-mac.sh finalize build/mac-release build/mac-release/Blaaa-1.0.0-1-macos-arm64-notary-input.zip
```

macOS 27의 깨끗한 VM이나 별도 테스트 Mac에서 최종 ZIP을 브라우저로 내려받고 아래 설치 절차대로 진행합니다. 첫 실행이 Gatekeeper를 통과하는지 확인합니다. 권한을 부여한 뒤 Apple 음성 모델 준비, 물리 Option 키 녹음, 전용 필드 입력을 확인합니다. Nano 다운로드와 받아쓰기도 확인합니다.

## 설치와 권한

1. ZIP을 풀고 `Blaaa.app`을 응용 프로그램 폴더로 옮깁니다. Finder에서 처음 실행합니다.
2. 메뉴 막대의 Blaaa 아이콘에서 **패널 보기**를 엽니다. 마이크 접근, 기기 제어 및 데이터 접근 또는 손쉬운 사용, 입력 모니터링을 허용합니다. 권한 변경 후 **키 감시 다시 연결**을 누르거나 앱을 재실행합니다.
3. **모델 준비**에서 한국어 또는 영어 Apple 온디바이스 모델을 받습니다. 최초 다운로드는 인터넷이 필요합니다. 설치한 언어의 인식은 Mac에서 처리합니다.
4. **전용 테스트 필드**에서 Option 키를 누른 채 말하고 놓아 입력을 확인합니다. iPhone 수신 기능을 켤 때는 로컬 네트워크 권한도 허용합니다.

FluidAudio의 Cohere Nano 경로에는 별도 Core ML 모델이 필요합니다. 모델을 원하는 사용자는 앱에 포함된 설치 스크립트를 실행한 뒤 **Cohere Nano 사용**을 켭니다. 스크립트는 Hugging Face의 고정 리비전에서 약 555 MB를 내려받고, SHA-256으로 검증한 뒤 `~/Library/Application Support/Blaaa/Models/Cohere-Nano/q8`에 설치합니다. ZIP에는 모델 가중치가 없습니다. [Cohere Nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano), [고정된 Core ML 변환본](https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml/tree/e7abe35295a4d6e7cea3d8c81655f7223f10b31f)

```sh
/bin/zsh /Applications/Blaaa.app/Contents/Resources/setup-nano-model.sh
```

## psycoder.dev 다운로드

공개 HTTPS 경로에는 최종 ZIP과 최종화 명령의 SHA-256만 올립니다. 비공개 저장소와 GitHub의 소스 아카이브는 계속 비공개로 둡니다. 사이트의 정적 파일 경로나 다운로드 전용 객체 저장소를 쓸 수 있습니다. Cloudflare R2를 사용하면 배포 파일 전용 버킷을 운영용 커스텀 도메인에 연결합니다. 저장소, 빌드 작업 디렉터리, 로컬 테스트 ZIP은 공개 경로에 두지 않습니다. [Cloudflare R2 공개 버킷](https://developers.cloudflare.com/r2/buckets/public-buckets/)

ZIP에는 FluidAudio 0.18.7의 Apache 2.0 라이선스가 포함됩니다. 빌드에서 FluidAudio의 선택형 TTS와 Diarizer 기능은 꺼져 있습니다. Apple 음성 모델과 Nano 가중치는 배포 서버에서 미러링하지 않습니다. 공개 배포 전에 앱 코드와 아이콘의 배포 권한을 프로젝트 소유자가 확인합니다. [FluidAudio 라이선스](https://github.com/FluidInference/FluidAudio/blob/a4a2679591e9c9c2fa73c417f60c5cdc1930bdfb/LICENSE)
