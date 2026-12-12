# MotionStudio

MotionStudio는 사진 앱과 파일 앱의 영상을 불러와 프레임을 확인하고, 지정한 영역을 추적해 데이터를 내보내는 iPadOS 17 이상용 네이티브 앱입니다. 영상은 기기 안에서 처리하며, 대상 기기는 iPad Pro 12.9 M1입니다.

## V2 추적 엔진

트래킹 패널의 **추적 엔진**에서 기존 Vision, OpenCV 고속, 고정밀 다중점, 평면 추적을 선택할 수 있습니다. 기존 Vision이 기본입니다. OpenCV 추적 결과에는 유효 특징점 수, 원본 픽셀 기준 재투영 오차, 회전·스케일 추정치가 표시됩니다. 변환된 네 꼭짓점은 추적 JSON에 포함됩니다.

[업스트림 검토와 V2 범위](docs/V2-UPSTREAMS.md) · [오픈소스 고지](THIRD_PARTY_NOTICES.md)

## 사용법

1. **열기 → 사진 앱에서 영상**으로 보관함의 영상을 선택하거나 **열기 → 파일 앱**에서 MOV 또는 MP4 파일을 선택합니다. iCloud에만 있는 영상은 내려받는 데 시간이 걸릴 수 있습니다. 앱은 프레임 타임스탬프를 읽고 원본 바이트를 로컬 프로젝트에 보관합니다.
2. 재생하거나 하단 슬라이더로 이동합니다. 이전·다음 프레임 버튼과 키보드 좌우 화살표는 인덱스에서 한 프레임씩 이동합니다. 일시 정지 상태에서는 AVFoundation이 반환한 시각이 선택한 프레임 PTS와 일치할 때만 선택 가능한 미리보기를 표시합니다.
3. 미리보기를 탭하거나 드래그해 피사체를 선택합니다. 상자 안쪽을 드래그하면 움직이고, 변과 모서리의 손잡이로 크기를 바꿀 수 있습니다. **추적 → 피사체 영역**에서는 위치와 크기를 0.25% 단위로 조정합니다. **정방향 추적**으로 분석을 시작합니다.
4. **보정 → 화면 가장자리**에서 **검은 여백 허용** 또는 **자동 채우기**를 선택합니다. 자동 채우기는 추적 이동량과 최소 줌을 기준으로 일정한 줌을 적용하고, 확대 한도에 도달하면 검은 화면이 생기지 않도록 이동량을 제한합니다. 줌으로 확보한 이동 범위 안에서 관측 좌표의 잔떨림도 추가로 보정합니다.
5. **보정 → 접근 속도 보정**은 피사체가 가까워지는 속도를 평활화해 느린 구간을 빠르게, 빠른 구간을 느리게 조정합니다. 강도는 0~100%, 재생 속도는 0.6~1.6배 범위입니다. 켜면 저장본의 영상과 오디오에도 적용합니다. **안정화 줌**은 100~250%로 확대해 보정 시 생기는 검은 가장자리를 줄입니다.
6. **내보내기 → 추적 JSON 내보내기** 또는 **추적 CSV 내보내기**로 원본 프레임 시각과 추적 데이터를 저장합니다.
7. **열기 → 프로젝트 기록**에서 지난 영상을 다시 엽니다. 현재 프로젝트의 최근 편집 시점도 복원할 수 있습니다. 프로젝트마다 영상 원본과 최근 편집본 15개까지 이 iPad에 저장합니다.

## 번호판 가리기와 동영상 저장

- **열기 → 사진 번호판 가리기**에서 사진을 선택합니다. 보관함에서 전달된 사진의 한국 번호판을 기기 안에서 인식하고, 모자이크 또는 주변색으로 가립니다. 자동 인식이 놓친 영역은 보정 화면 위에 직접 드래그해 추가할 수 있습니다. 결과는 **사진 앱에 저장**으로 새 JPEG 항목에 저장합니다.
- 영상에서는 트래킹 패널의 **번호판 자동 찾기**로 전체 영상을 분석합니다. 일정 간격으로 숫자와 한글을 인식하고, 사이의 프레임은 Vision으로 추적합니다. **선택 영역도 가리기**로 현재 프레임에서 누락된 대상의 추적을 추가할 수 있습니다. 재생해서 가려진 범위를 확인하세요.
- 정지 상태에서 타임라인을 추적 점프가 난 프레임으로 옮기고 **이 프레임부터 수정**을 누릅니다. 피사체 상자를 다시 그린 뒤 **수정 적용**을 누르면 그 프레임부터 재추적합니다. 그 전의 추적 데이터는 유지합니다.
- 상단 전체화면 아이콘으로 편집 패널을 접고 영상과 타임라인을 넓게 볼 수 있습니다. 하단에는 설치된 버전과 빌드 번호가 표시됩니다.
- **내보내기 → 동영상을 사진 앱에 저장**에서 결과를 저장합니다. 편집본은 8비트 SDR로 인코딩합니다. xvYCC 영상(`TransferFunction#11`)은 사용자가 동의하면 Rec.709로 변환합니다. 표시 크기, 프레임 수, 색 정보, 오디오 유무와 프레임 시각을 검사합니다. 속도 보정이 꺼져 있으면 원본의 상대 프레임 시각을, 켜져 있으면 보정 구간의 새 시각을 기준으로 검사합니다. HDR·고비트 심도·비트 심도 미확인 영상의 편집본 저장에는 오류를 표시합니다.
- **편집본을 파일로 저장**에서 MOV 또는 MP4를 선택합니다. **원본 파일 그대로 복사**는 영상 파일을 재인코딩하지 않고 파일 앱으로 내보냅니다. 편집 결과를 보존하려면 MOV 또는 MP4를 사용합니다.
- 상단 이름 또는 **열기 → 앱 이름 및 아이콘**에서 작업 화면 이름과 아이콘을 바꿀 수 있습니다. 홈 화면 이름을 바꾸려면 IPA 패키징 시 이름을 지정하거나 단축어 앱에서 **앱 열기 → 홈 화면에 추가**를 사용합니다.

## 빌드와 설치

macOS와 iOS 17 이상 iPad 시뮬레이터가 설치된 Xcode에서 실행합니다.

```bash
brew install xcodegen cmake ninja
scripts/build-opencv.sh iphoneos arm64
xcodegen generate
open MotionStudio.xcodeproj
```

iPad 시뮬레이터를 사용하려면 먼저 `scripts/build-opencv.sh iphonesimulator "$(uname -m)"`을 실행하고, Xcode에서 `MotionStudio` 스킴과 iPad 시뮬레이터를 선택합니다. Run은 편집기를 실행하고 Test는 미디어 경로, 추적, 데이터 출력, 사진 앱용 영상 렌더링을 검사합니다.

macOS에서는 다음과 같이 OpenCV 연동 테스트와 비교 보고서를 생성할 수 있습니다.

```bash
scripts/build-opencv.sh macosx "$(uname -m)"
MOTIONSTUDIO_OPENCV_PREFIX="$PWD/build/opencv/macosx" \
MOTIONSTUDIO_BENCHMARK_PATH="$PWD/build/host-benchmark.json" swift test
```
 짧은 합성 H.264 1080p30·4K30·4K60 픽스처는 소스 및 편집본의 표시 크기, 비트 심도, PTS를 비교합니다. 이 검사는 iPad 실기기의 지속 처리량과 발열 측정을 대신하지 않습니다.

GitHub Actions의 **Build iPadOS IPA**는 `main` 및 `codex/motionstudio-v2` push, `main` 대상 PR과 수동 실행으로 설정되어 있습니다. 실행의 Artifacts에서 **MotionStudio-Install** ZIP을 내려받고 **나의 iPad**에 저장한 뒤 압축을 풉니다. ZIP 안의 `MotionStudio.ipa`를 SideStore에서 엽니다. 수동 실행이 가능한 저장소에서는 `app_display_name`으로 홈 화면 이름을 지정할 수 있습니다. CI는 인증서, 프로비저닝 프로파일, 특수 권한 없이 ARM64 앱을 패키징합니다.

로컬에서 동일한 장치 빌드를 생성하는 명령은 다음과 같습니다.

```bash
xcodebuild build -project MotionStudio.xcodeproj -scheme MotionStudio \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath build/device ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO

scripts/package-ipa.sh build/device/Build/Products/Release-iphoneos/MotionStudio.app build/MotionStudio.ipa
```

홈 화면 표시 이름은 `package-ipa.sh`의 세 번째 인수로 지정할 수 있습니다.

## 추적 JSON 및 CSV 계약

| 필드 | 의미 |
| --- | --- |
| `schemaVersion` | 현재 1 |
| `coordinateSpace` | `encodedPixelsTopLeft`. 원본 인코딩 래스터의 좌상단 원점이며 x는 오른쪽, y는 아래쪽으로 증가 |
| `source` | 파일명, 원본과 표시 크기, 명목 FPS, 코덱 및 확인 가능한 트랙 메타데이터 |
| `samples[].frameIndex` | 소스 영상의 표시 순서 기준 0부터 시작하는 프레임 인덱스 |
| `samples[].presentationTime` | 원본 트랙의 `value`, `timescale`, `epoch`. 같은 epoch 내 시각은 `value / timescale`초이며 FPS로 재계산하지 않음 |
| `samples[].bounds` | 원본 픽셀 단위의 소수 좌표 `x`, `y`, `width`, `height`. 추적이 끊긴 프레임에서는 생략 |
| `samples[].state` | `seed`, `tracked`, `lost` |
| `samples[].confidence` | 선택한 엔진의 신뢰도. Vision과 OpenCV는 서로 다른 기준으로 계산합니다. 사용자 지정 시작 프레임에서는 생략 |
| `samples[].motion` | OpenCV가 찾은 원본 픽셀 좌표의 네 꼭짓점, 회전·스케일, 재투영 오차, 유효 특징점 수 및 재탐색 여부 |
| `termination` | `endOfClip` 또는 `targetLost`. 실패 프레임 이후 시각은 결과 범위 밖 |

CSV는 UTF-8이며 프레임마다 한 행을 기록합니다. `pts_value`, `pts_timescale`, `pts_epoch`는 JSON과 같은 유리수 시각입니다. `x`, `y`, `box_width`, `box_height`는 원본 픽셀 좌표이며 추적 실패 시 빈 칸으로 기록됩니다. `source_width`, `source_height`에는 인코딩 래스터 크기를 기록합니다.

## 처리 경로와 제한

- **Media**는 파일 복사, 메타데이터, 디코딩된 프레임의 타이밍 인덱스, 미리보기, 순차 디코더를 담당합니다. 재생에는 AVPlayer를 사용합니다. 일시 정지 미리보기는 긴 변 최대 2048 픽셀입니다. 분석 프록시는 Vision 960, OpenCV 고속 720, 고정밀·평면 1440 픽셀까지 사용합니다.
- **Tracking**은 원본 크기 디코더에서 프레임 단위로 읽어 Core Image로 분석 프록시를 만들고 선택한 엔진에 전달합니다. 프록시 풀은 최대 3개 버퍼를 허용합니다. 추적 결과의 정규 좌표를 원본 픽셀로 환산합니다. 프레임 이미지는 전체 영상을 메모리에 쌓지 않으며, PTS 인덱스와 추적 기록은 프레임 수에 비례해 메모리를 사용합니다. 가져오기에서는 재생 타임라인의 PTS를 확인하기 위해 소스를 한 차례 순차 디코딩하므로 긴 영상은 열기까지 시간이 걸릴 수 있습니다.
- **Export**는 JSON/CSV와 별도의 동영상 호환 출력 경로를 제공합니다. 호환 출력은 분석용 BGRA 프록시 대신 원본 자산을 Core Image 합성에 공급합니다. 화면 이동과 확대는 영역 손실이나 보간을 일으킬 수 있으며, 호환 인코딩은 압축 손실도 발생할 수 있습니다.
- 첫 버전의 입력은 AVFoundation에서 재생 가능한 단일 비디오 트랙과 고유한 표시 PTS로 제한됩니다. 일반적인 직각 회전과 반사 변환을 모델링하며 비표준 변환, 비정방형 픽셀과 클린 어퍼처의 표시 차이는 추가 검증이 필요합니다. 코덱의 실제 디코딩 실패는 미리보기 또는 추적 시 오류로 나타날 수 있습니다. 확인되지 않은 비트 심도와 색 정보는 미표기로 표시합니다.
- 6000×4000과 8K, HDR, 장시간 영상의 실제 기기 검증은 별도입니다. FFV1/MKV와 무손실 이미지 시퀀스, 역방향 타임라인 추적, 여러 타깃을 따로 지정하는 기능, 프로젝트 자동 저장과 복구는 후속 범위입니다. 프로세스가 끝나면 현재 편집 세션은 복구되지 않습니다.

[개발 및 검증 체크리스트](docs/ROADMAP.md)
