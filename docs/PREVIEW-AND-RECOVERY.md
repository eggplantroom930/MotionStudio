# MotionStudio 2.10 미리보기와 추적 복귀

## 화면 조작

- 사진과 영상의 미리보기는 1~6배 확대와 원본·수정본 비교를 공유합니다. 영상 안정화, 가림, 크롭 및 원본 픽셀 좌표는 미리보기 배율과 독립적입니다. 재생 중에 원본 비교를 시작하면 같은 시점에서 일시정지합니다.
- 결과 보기에서 사각형, 꼭짓점과 편집 가이드를 숨길 수 있습니다. 선택한 마스크를 드래그하면 미리보기에서 그 마스크의 가림 효과를 임시로 숨겨 피사체 윤곽을 드러냅니다. 다른 가림과 저장된 마스크 설정은 유지합니다.
- 사진 편집기를 열면 선택기가 바로 표시됩니다. iPadOS의 연속 선택 동작으로 썸네일을 하나 탭할 때 편집기로 전달합니다. 새 사진 작업의 미리보기는 사진 선택 결과와 해당 렌더링 요청에 연결합니다.

## 피사체 추적

**OpenCV 입체 물체 · 자세 변화**는 검증된 다중점의 아핀 업데이트, 최근·시작 모습의 특징과 영역 내부의 외곽 추정을 결합합니다. 3차원 좌표나 카메라 자세 추정 기능은 별도입니다. 외곽의 대비가 약하거나 화면 밖으로 나가면 특징점 기준의 위치 계산이 계속 적용됩니다.

**놓친 피사체 자동으로 다시 찾기**는 일반 추적과 시네마틱에서 사용할 수 있습니다. 기본값은 꺼짐이며 프로젝트에 저장됩니다. OpenCV 경로는 신뢰할 수 있는 특징점이 다시 일치할 때까지 최대 약 3초 또는 180프레임 동안 검색합니다. Vision과 고속 경로는 토글이 켜져 있을 때만 검증용 추적기를 함께 실행합니다. 결과 데이터에는 가려진 동안의 프레임과 타임스탬프를 미추적으로 보존합니다. 안정화는 복귀 구간에 맞춰 이어지고 선택 사각형은 검증된 프레임에서만 표시됩니다. 자동 재탐색의 성패는 물체의 특징과 가려진 기간에 따라 달라집니다.

## 모델과 검증

| 항목 | 상태 |
| --- | --- |
| OpenCV 입체 물체 | 일반 및 시네마틱에서 선택 가능합니다. Linux 네이티브 검증을 수행했습니다. |
| XFeat 복귀 모델 | VerLab 공식 체크포인트를 희소 특징점 ONNX로 변환했습니다. ONNX 빌드의 일반 추적 및 시네마틱에서 선택할 수 있습니다. Linux에서 공식 모델 그래프, ONNX 및 앱의 C++ 복귀 경로를 검증했습니다. |
| YOLOv9 번호판 감지 6종 | 현재 C++ 추론 어댑터와 ONNX Runtime 기준 결과를 Linux에서 다시 대조했습니다. |
| YuNet, CoTracker3, BootsTAPIR v2 | 기존 실행 경로를 유지합니다. GitHub Actions는 포인트 가중치 포함 옵션과 관계없이 감지용 ONNX Runtime을 연결합니다. 포인트 가중치가 없는 설치본에서는 모델 관리에 표시합니다. |
| SAM 2.1 영상, 표준 TAPIR 및 온라인 TAPIR 계열 | 공식 가중치 다운로드 요청이 개발 환경에서 HTTP 403을 반환했습니다. 이번 변경에서 변환이나 새 모델 패키징을 확인하지 못했습니다. |

Linux에서 6프레임 가림과 비슷하게 보이는 다른 물체를 포함한 합성 입체 영상을 검증했습니다. 입체 모드는 피사체가 보이는 40프레임을 추적했고 다시 보이는 첫 프레임에 복귀했습니다. 기존 고정밀 모드는 가림 앞의 20프레임을 추적했습니다. 입체 모드의 중심 RMS는 480×320 기준 4.47픽셀이었습니다. 저장소의 별도 인코딩 가림 영상에서도 미추적 프레임 13~15를 건너뛰고 16프레임에 복귀했습니다. XFeat도 같은 합성 영상에서 40프레임을 추적했고 첫 복귀 프레임을 찾았습니다. 중심 RMS는 12.90픽셀로, 이 영상에서는 OpenCV 입체 모드의 위치 오차가 더 작았습니다. 이 수치는 실촬영 영상, iPad 속도 또는 검출률을 나타내지 않습니다.

기존 Linux용 OpenCV 빌드가 있는 저장소 루트에서 다음과 같이 재현할 수 있습니다.

```bash
g++ -std=c++17 -O2 -Wall -Wextra -Werror \
  -Ibuild/opencv/linux/include/opencv4 -INative/OpenCVTrackingBridge/include \
  scripts/verify-turning-target.cpp Native/OpenCVTrackingBridge/OpenCVTrackingBridge.cpp \
  -Lbuild/opencv/linux/lib \
  -lopencv_video -lopencv_calib3d -lopencv_features2d -lopencv_flann \
  -lopencv_imgproc -lopencv_core -lz -lpthread -ldl -o /tmp/ms-turning-target-test
/tmp/ms-turning-target-test
```


### XFeat 모델 재현

공식 저장소의 `e92685f57f8318b18725c5c8c0bd28c7fe188d9a` 리비전과 해당 `weights/xfeat.pt` 파일을 사용합니다. `scripts/ai/export-xfeat.py`는 가중치의 SHA-256을 확인하고 PyTorch와 ONNX에서 좌표, 신뢰도 및 기술자를 대조합니다. Linux 기준 유효한 특징점 1,024개가 모두 대응됐고 기술자 최대 차이는 약 0.00000123이었습니다. 변환한 ONNX는 약 3.9MB입니다.

```bash
python scripts/ai/export-xfeat.py --upstream /path/to/accelerated_features \
  --weights /path/to/accelerated_features/weights/xfeat.pt --out build/ai-models
```

`project-ai.yml`은 이미 검증한 `ThirdParty/XFeat/xfeat.onnx`를 설치본에 포함합니다. ARM64 빌드는 앱에 포함한 파일의 SHA-256을 검사합니다. ONNX 빌드에서는 추적 엔진의 **입체 물체 · XFeat 복귀 모델**을 선택합니다. 카메라 위치가 안정적으로 잡히는 동안에는 OpenCV로 추적하고, 물체를 놓치면 검증된 XFeat 특징점으로 같은 물체를 다시 찾습니다. [라이선스](../THIRD_PARTY_NOTICES.md)


이 작업 환경에서 Swift 구문, 빌드 구성 파일 및 네이티브 추론을 확인했습니다. iPadOS 컴파일과 시뮬레이터 실행은 macOS Runner가 필요합니다. 현재 코드의 macOS 26 작업은 GitHub 계정 결제 또는 지출 한도 문제로 시작되지 않았습니다. macOS 15에서도 같은 코드를 요청했으며 설치본 생성 여부는 Actions에서 확인할 수 있습니다. iPad 실기기의 제스처, 실촬영 영상의 추적 정확도 및 성능은 미검증입니다. [macOS 26 빌드](https://github.com/eggplantroom930/MotionStudio/actions/runs/49304588591) · [macOS 15 빌드](https://github.com/eggplantroom930/MotionStudio/actions/runs/49303879914)
