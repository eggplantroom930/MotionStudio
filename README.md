# MotionStudio

MotionStudio는 사진 앱과 파일 앱의 영상을 불러와 프레임을 확인하고, 지정한 영역을 추적해 데이터를 내보내는 iPadOS 17 이상용 네이티브 앱입니다. 영상은 기기 안에서 처리하며, 대상 기기는 iPad Pro 12.9 M1입니다.

## 사용법

1. **열기 → 사진 앱**에서 보관함의 영상을 선택하거나 **열기 → 파일 앱**에서 MOV 또는 MP4 파일을 선택합니다. 사진 앱에서는 시스템 선택기로 고른 영상의 현재 인코딩을 요청합니다. iCloud에만 있는 영상은 내려받는 데 시간이 걸릴 수 있습니다. 앱은 전달받은 영상의 임시 사본을 만들고 프레임 타임스탬프를 읽습니다.
2. 재생하거나 하단 슬라이더로 이동합니다. 이전·다음 프레임 버튼과 키보드 좌우 화살표는 인덱스에서 한 프레임씩 이동합니다. 일시 정지 상태에서는 AVFoundation이 반환한 시각이 선택한 프레임 PTS와 일치할 때만 선택 가능한 미리보기를 표시합니다.
3. 미리보기를 탭하거나 드래그해 피사체를 선택합니다. **영상 정보** 패널의 **피사체 영역**에서 중심 위치와 크기를 0.25% 단위로 조정할 수 있습니다. **정방향 추적**으로 분석을 시작합니다. **영역 다시 조정**은 기존 추적 상자에서 다시 선택하고, **피사체 초기화**는 선택 영역과 추적 결과를 지웁니다.
4. 타임라인을 이동하거나 재생해 추적 박스를 확인합니다. **피사체 고정**을 켜면 시작 위치를 기준으로 피사체 움직임을 보정합니다. 미리보기는 추적 좌표의 잔떨림을 줄이고 실제 프레임 시간 사이의 보정 위치를 보간합니다. **보정 강도**는 0~100%이며, 이동한 화면 바깥은 검게 표시됩니다. 피사체를 놓치면 해당 프레임에 실패 지점을 표시하고 보정을 서서히 해제합니다.
5. **접근 속도 보정**은 추적 상자의 크기가 커지는 속도를 보고 재생 속도를 조절합니다. 강도 0~100%와 0.6~1.6배의 재생 속도 범위를 사용합니다. **안정화 줌**은 100~250%로 화면을 확대해 보정 시 생기는 검은 가장자리를 줄입니다.
6. **JSON 내보내기**로 원본 프레임 시각과 추적 데이터를 저장합니다. 피사체 고정, 접근 속도 보정과 줌은 미리보기에 적용됩니다.

## 빌드와 설치

macOS와 iOS 17 이상 iPad 시뮬레이터가 설치된 Xcode에서 실행합니다.

```bash
brew install xcodegen
xcodegen generate
open MotionStudio.xcodeproj
```

Xcode에서 `MotionStudio` 스킴과 iPad 시뮬레이터를 선택합니다. Run은 편집기를 실행하고 Test는 프레임 인덱스, 좌표 변환, JSON 계약과 VFR 파일의 가져오기·미리보기·디코딩을 검사합니다.

macOS에서는 `swift test`로 같은 미디어·JSON 로직을 시뮬레이터 없이 검사할 수 있습니다.

GitHub Actions의 **Build iPadOS IPA**는 `main` push, `main` 대상 PR, 수동 실행을 지원합니다. 기본 실행은 macOS 공유 로직 테스트를 수행합니다. 수동 실행에서 `ipad_simulator`를 선택하면 iPad 시뮬레이터 테스트도 수행합니다. 실행의 Artifacts에서 **MotionStudio.ipa**를 내려받고 ZIP 안의 `MotionStudio.ipa`를 iPad에서 SideStore로 엽니다. SideStore에서 무료 Apple 계정으로 다시 서명한 후 설치합니다. CI는 인증서, 프로비저닝 프로파일, 특수 권한 없이 ARM64 앱을 패키징합니다.

로컬에서 동일한 장치 빌드를 생성하는 명령은 다음과 같습니다.

```bash
xcodebuild build -project MotionStudio.xcodeproj -scheme MotionStudio \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath build/device ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO

scripts/package-ipa.sh build/device/Build/Products/Release-iphoneos/MotionStudio.app build/MotionStudio.ipa
```

## 추적 JSON 계약

| 필드 | 의미 |
| --- | --- |
| `schemaVersion` | 현재 1 |
| `coordinateSpace` | `encodedPixelsTopLeft`. 원본 인코딩 래스터의 좌상단 원점이며 x는 오른쪽, y는 아래쪽으로 증가 |
| `source` | 파일명, 원본과 표시 크기, 명목 FPS, 코덱 및 확인 가능한 트랙 메타데이터 |
| `samples[].frameIndex` | 소스 영상의 표시 순서 기준 0부터 시작하는 프레임 인덱스 |
| `samples[].presentationTime` | 원본 트랙의 `value`, `timescale`, `epoch`. 같은 epoch 내 시각은 `value / timescale`초이며 FPS로 재계산하지 않음 |
| `samples[].bounds` | 원본 픽셀 단위의 소수 좌표 `x`, `y`, `width`, `height`. 추적이 끊긴 프레임에서는 생략 |
| `samples[].state` | `seed`, `tracked`, `lost` |
| `samples[].confidence` | Vision 결과가 있을 때의 값. 사용자 지정 시작 프레임에서는 생략 |
| `termination` | `endOfClip` 또는 `targetLost`. 실패 프레임 이후 시각은 결과 범위 밖 |

## 처리 경로와 제한

- **Media**는 파일 복사, 메타데이터, 디코딩된 프레임의 타이밍 인덱스, 미리보기, 순차 디코더를 담당합니다. 재생에는 AVPlayer를 사용합니다. 일시 정지 미리보기는 최대 2048 픽셀, 분석 프록시는 긴 변 최대 960 픽셀입니다.
- **Tracking**은 원본 크기 디코더에서 프레임 단위로 읽어 Core Image 프록시와 Vision에 전달합니다. 프록시 풀은 최대 3개 버퍼를 허용합니다. Vision 정규 좌표를 원본 픽셀로 환산합니다. 프레임 이미지는 전체 영상을 메모리에 쌓지 않으며, PTS 인덱스와 추적 기록은 프레임 수에 비례해 메모리를 사용합니다. 가져오기에서는 재생 타임라인의 PTS를 확인하기 위해 소스를 한 차례 순차 디코딩하므로 긴 영상은 열기까지 시간이 걸릴 수 있습니다.
- **Export**는 원본 영상과 분리된 JSON을 만듭니다. 8비트 BGRA 분석 경로는 최종 렌더링의 입력으로 쓰지 않습니다. 후속 GPU 렌더링과 무손실 인코딩은 원본과 원본 포맷에서 별도로 시작하도록 설계합니다.
- 첫 버전의 입력은 AVFoundation에서 재생 가능한 단일 비디오 트랙과 고유한 표시 PTS로 제한됩니다. 일반적인 직각 회전과 반사 변환을 모델링하며 비표준 변환, 비정방형 픽셀과 클린 어퍼처의 표시 차이는 추가 검증이 필요합니다. 코덱의 실제 디코딩 실패는 미리보기 또는 추적 시 오류로 나타날 수 있습니다. 확인되지 않은 비트 심도와 색 정보는 미표기로 표시합니다.
- 6000×4000과 8K, HDR, 장시간 영상의 실제 기기 검증은 별도입니다. 영상 보정·렌더링·인코딩, 역방향 및 다중 영역 추적, 프로젝트 자동 저장과 복구는 후속 범위입니다. 프로세스가 끝나면 현재 편집 세션은 복구되지 않습니다.

[개발 및 검증 체크리스트](docs/ROADMAP.md)
