# Blaaa Mac 배포

Apple Silicon Mac의 macOS 27.0 이상용 DMG입니다. 파일명은 `Resources/Info.plist`의 버전과 빌드 번호를 사용합니다. 예를 들어 `1.0.1 (14)`의 웹사이트 파일명은 `Blaaa-1.0.1-14-macos-arm64.dmg`입니다. 지원 Mac은 [Apple 호환성 목록](https://support.apple.com/en-us/127255)에서 확인합니다.

## DMG 만들기

Xcode 27 SDK가 설치된 Apple Silicon Mac에서 배포할 커밋을 체크아웃합니다. 스크립트는 Git HEAD의 추적 파일과 `Package.resolved`에 고정된 FluidAudio로 빌드합니다. dmgbuild는 현재 사용자의 Finder 설정과 별도로 디스크 이미지의 아이콘 위치를 저장합니다. [dmgbuild](https://dmgbuild.readthedocs.io/en/stable/settings.html)

```sh
mkdir -p build/mac-release
python3 -m venv build/mac-dmg-tools
. build/mac-dmg-tools/bin/activate
python3 -m pip install dmgbuild==1.6.7 ds_store==1.3.1 mac_alias==2.2.0
./scripts/release-mac.sh candidate build/mac-release
```

`-local-test.dmg`는 Finder 배치와 ad-hoc 서명 앱 복사를 확인하는 로컬 검증용입니다.

```sh
BLAAA_DEVELOPER_ID=YOUR_DEVELOPER_ID_SHA1 \
BLAAA_SPARKLE_PUBLIC_KEY=YOUR_PROVISIONED_PUBLIC_KEY \
./scripts/release-mac.sh prepare build/mac-release
```

위 명령의 `YOUR_DEVELOPER_ID_SHA1`을 Developer ID Application 인증서의 실제 SHA-1로 바꿉니다. 서명에는 대응하는 키체인 개인 키가 필요합니다. 스크립트는 hardened runtime과 마이크 entitlement가 있는 앱을 서명합니다. 앱을 읽기 전용 DMG에 넣고 DMG에도 보안 타임스탬프로 서명해 `-notary-input.dmg`를 만듭니다. [Apple의 웹 배포 패키징](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution), [오디오 입력 entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.device.audio-input)

별도로 승인된 공증 절차에서 `-notary-input.dmg`를 제출합니다. Apple 공증 서비스 인증에는 App Store Connect API 키 또는 Apple 계정의 앱 암호 기반 인증이 필요합니다. 결과가 `Accepted`이고 로그를 확인한 뒤 같은 DMG를 최종화 명령에 넘깁니다. 스크립트는 사본에 티켓을 붙이고 DMG의 서명과 Gatekeeper 판정을 확인합니다. 읽기 전용으로 마운트하고 격리 경로에 복사한 앱의 서명까지 확인한 뒤 최종 DMG와 SHA-256을 출력합니다. [Apple 공증 절차](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow/)

```sh
./scripts/release-mac.sh finalize build/mac-release build/mac-release/Blaaa-1.0.1-14-macos-arm64-notary-input.dmg
```

macOS 27의 깨끗한 VM이나 별도 테스트 Mac에서 최종 DMG를 브라우저로 내려받고 아래 설치 절차대로 진행합니다. 첫 실행이 Gatekeeper를 통과하는지 확인합니다. 권한을 부여한 뒤 Apple 음성 모델 준비, 물리 Option 키 녹음, 전용 필드 입력을 확인합니다. Nano 다운로드와 받아쓰기도 확인합니다.

## 설치와 권한

**English** Open the DMG and drag Blaaa to Applications. Eject the disk image, then open Blaaa from Applications.

1. DMG를 엽니다. Finder 창에서 왼쪽 **Blaaa** 아이콘을 오른쪽 **응용 프로그램** 폴더로 드래그합니다. 복사가 끝나면 디스크 이미지를 추출하고 응용 프로그램 폴더에서 Blaaa를 실행합니다.
2. 메뉴 막대의 Blaaa 아이콘에서 **패널 보기**를 엽니다. 마이크 접근, 기기 제어 및 데이터 접근 또는 손쉬운 사용, 입력 모니터링을 허용합니다. 권한 변경 후 **키 감시 다시 연결**을 누르거나 앱을 재실행합니다.
3. **모델 준비**에서 한국어 또는 영어 Apple 온디바이스 모델을 받습니다. 최초 다운로드는 인터넷이 필요합니다. 설치한 언어의 인식은 Mac에서 처리합니다.
4. **전용 테스트 필드**에서 Option 키를 누른 채 말하고 놓아 입력을 확인합니다. iPhone 수신 기능을 켤 때는 로컬 네트워크 권한도 허용합니다.

FluidAudio의 Cohere Nano 경로에는 별도 Core ML 모델이 필요합니다. 모델을 원하는 사용자는 앱에 포함된 설치 스크립트를 실행한 뒤 **Cohere Nano 사용**을 켭니다. 스크립트는 Hugging Face의 고정 리비전에서 약 555 MB를 내려받고, SHA-256으로 검증한 뒤 `~/Library/Application Support/Blaaa/Models/Cohere-Nano/q8`에 설치합니다. DMG에는 모델 가중치가 없습니다. [Cohere Nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano), [고정된 Core ML 변환본](https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml/tree/e7abe35295a4d6e7cea3d8c81655f7223f10b31f)

```sh
/bin/zsh /Applications/Blaaa.app/Contents/Resources/setup-nano-model.sh
```

## 앱 언어 리소스

영어와 한국어 문자열 테이블은 `Resources/en.lproj`와 `Resources/ko.lproj`에 커밋합니다. 각 폴더의 `InfoPlist.strings`, `Localizable.strings` 등 `.strings` 및 `.stringsdict` 파일은 앱 서명 전에 `Blaaa.app/Contents/Resources` 아래의 같은 언어 폴더로 복사합니다. 앱에서 `Bundle.main`을 기준으로 문자열을 찾습니다. `InfoPlist.strings`에 `CFBundleDisplayName`과 `CFBundleName`을 함께 번역하고, 개발 언어는 `Resources/Info.plist`의 `CFBundleDevelopmentRegion`에 지정합니다. [Apple 번들 리소스](https://developer.apple.com/library/archive/documentation/CoreFoundation/Conceptual/CFBundles/BundleTypes/BundleTypes.html), [Finder 표시 이름](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPFileSystem/Articles/DisplayNames.html)

설치 번들은 `Bundle.main`의 언어 폴더를 읽습니다. SwiftPM의 `BlaaaLocalization` 리소스 번들은 번들 밖에서 실행하는 개발 빌드와 테스트에 사용합니다. [SwiftPM 리소스 번들](https://developer.apple.com/documentation/xcode/bundling-resources-with-a-swift-package)

## 자동 업데이트 통합

빌드 14는 Sparkle을 포함하는 첫 버전입니다. 자동 업데이트를 사용하려면 빌드 13에서 빌드 14로 이동할 때 서명 및 공증된 DMG를 한 번 설치합니다. [Blaaa 업데이트 배포 절차](mac-updates.md)

`scripts/release-mac.sh`는 앱을 서명하기 전에 `scripts/sparkle-bundle.sh`로 프레임워크를 `Contents/Frameworks`에 넣습니다. 프레임워크 내부 심볼릭 링크와 각 도구의 권한 설정을 보존합니다. 배포용은 헬퍼와 XPC 서비스, 프레임워크, 앱 순서로 Developer ID 서명합니다. 앱은 Sparkle의 HTTPS 피드 URL과 업데이트 검증용 공개 키를 번들에 넣습니다. 업데이트 서명용 개인 키는 배포 시스템의 보호된 키 저장소에 둡니다. [Sparkle 중첩 서명](https://sparkle-project.org/documentation/sandboxing/), [Apple 중첩 코드 서명](https://developer.apple.com/documentation/xcode/using-the-latest-code-signature-format)

패키징 검사는 고정 버전의 프레임워크 링크 구조와 앱의 `@rpath` 연결을 확인합니다. Developer ID 배포용에는 같은 팀의 중첩 서명과 서명 검증용 설정이 필요합니다.

`candidate`는 ad-hoc 서명을 적용하고 업데이트 URL과 공개 키를 넣지 않습니다. `prepare`에는 `BLAAA_DEVELOPER_ID`와 지급된 `BLAAA_SPARKLE_PUBLIC_KEY`가 필요합니다. `scripts/sparkle-appcast.py`에는 `finalize`가 티켓 검증까지 마친 DMG를 전달합니다.

서명, 공증, 티켓 첨부를 마친 DMG에서만 업데이트 피드를 생성합니다. 최종 DMG 바이트로 EdDSA 서명, 바이트 길이, SHA-256을 산출하고, `CFBundleVersion`이 기존 배포 빌드보다 큰지 확인합니다. 피드에는 최종 HTTPS 다운로드 URL, 빌드·표시 버전, 최소 macOS, 길이와 업데이트 서명을 기록합니다. 같은 DMG를 격리된 설치본의 자동 업데이트 경로에서 검증한 뒤 게시할 수 있습니다. [Sparkle 업데이트 배포](https://sparkle-project.org/documentation/publishing/)

## psycoder.dev 다운로드

공개 HTTPS 경로에는 최종 DMG와 최종화 명령의 SHA-256만 올립니다. 비공개 저장소와 GitHub의 소스 아카이브는 계속 비공개로 둡니다. 사이트의 정적 파일 경로나 다운로드 전용 객체 저장소를 쓸 수 있습니다. Cloudflare R2를 사용하면 배포 파일 전용 버킷을 운영용 커스텀 도메인에 연결합니다. Apple Silicon, macOS 27 이상, 파일 크기와 SHA-256을 다운로드 옆에 표시합니다. [Cloudflare R2 공개 버킷](https://developers.cloudflare.com/r2/buckets/public-buckets/)

앱에는 FluidAudio 0.18.7의 Apache 2.0 라이선스가 포함됩니다. 빌드에서 FluidAudio의 선택형 TTS와 Diarizer 기능은 꺼져 있습니다. Apple 음성 모델과 Nano 가중치는 배포 서버에서 미러링하지 않습니다. 공개 배포 전에 앱 코드와 아이콘의 배포 권한을 프로젝트 소유자가 확인합니다. [FluidAudio 라이선스](https://github.com/FluidInference/FluidAudio/blob/a4a2679591e9c9c2fa73c417f60c5cdc1930bdfb/LICENSE)

## Preserved third-party notices

The drag-install image includes the shipped `Resources/ThirdPartyNotices.txt` beside the app and Applications shortcut. The notice header identifies the release version and build; component license and attribution texts are preserved. Release provenance records the source commit and notice checksum, and packaging verifies that the image carries the source notice bytes unchanged alongside the app’s FluidAudio license. Model weights are not included.
