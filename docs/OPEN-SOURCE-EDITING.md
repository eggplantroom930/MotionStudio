# MotionStudio 2.11 속도 보정과 오픈소스

## 앱에 연결한 기능

| 기능 | 실행 경로 | 부하 기준 |
| --- | --- | --- |
| 속도 곡선 | 크기 기울기, OpenCV 양방향 Kalman, OpenCV Huber 회귀 | 가벼움, 균형, 고정밀 순. 크기 신호를 초당 약 11회로 제한해 원본 FPS와 분석 부하를 분리 |
| 속도용 피사체 측정 | OpenCV LK, 다중점 추적, 입체 물체 추적, XFeat 재획득, CoTracker3와 TAPIR 계열 | 파일 크기와 부하 등급은 아래 표 참조 |
| 배경 안정화 | OpenCV 이동 추정 또는 배경 특징점 기반 분석 | 긴 변 512px 또는 768px 분석. 출력은 원본 크기 |
| 모션 블러 | Core Image 방향 블러 또는 움직임 경로를 최대 9회 샘플링하는 셔터 합성 | 가벼움 또는 고품질. 영상 픽셀 크기와 모션 크기에 따라 렌더링 부하 변화 |
| 컷 편집 | AVFoundation의 유리수 프레임 시각과 프로젝트별 편집 상태 | 비파괴 분할·삭제·이름 변경·개별 저장과 이번 편집 세션의 실행 취소·다시 실행 |

속도 보정에서 **피사체 측정 모델**과 **속도 곡선**을 각각 정할 수 있습니다. 전체 모델판에서 CoTracker3 또는 TAPIR를 골라 **선택 모델로 속도 다시 측정**을 누르면 그 모델의 추적 결과를 속도 계산에 사용합니다. 미리보기와 영상·PNG 내보내기가 같은 크기 신호와 보정 강도를 사용합니다. 최소 길이와 크기 변화에 도달하지 않은 구간은 원래 속도로 재생합니다. 회전·크롭 때문에 화면에서 보이는 크기가 바뀌는 경우가 있어 추적할 모양을 물체에 맞추는 것이 중요합니다.

**시네마틱**에서 최대 확대가 자동 크롭 한도를 정합니다. 일반 보정의 확대는 직접 지정합니다. 모션 블러는 추적한 물체 또는 카메라의 공통 변위를 사용한 방향 효과입니다. 가림을 먼저 합성하고 장면 경계를 건너뛰지 않습니다.

**설치**에는 iPadOS 17 이상이 필요합니다. GitHub ZIP을 풀어 `MotionStudio.ipa`를 SideStore에서 선택합니다. 전체 모델판에는 CoTracker3와 TAPIR 계열 가중치가 함께 들어갑니다. [경량판 ZIP](https://github.com/eggplantroom930/MotionStudio/actions/runs/49737837198/artifacts/16969934433) · [전체 모델판 ZIP](https://github.com/eggplantroom930/MotionStudio/actions/runs/49737833775/artifacts/16971790533)

macOS의 테스트 66개와 iPad 시뮬레이터의 테스트 69개가 통과했습니다. 시뮬레이터에서 포인트 모델 4종의 영상 추론과 컷 이름·삭제의 실행 취소·다시 실행을 검증했습니다. iPad Pro M1 실기기 설치·제스처·성능은 미검증입니다. [빌드와 테스트 로그](https://github.com/eggplantroom930/MotionStudio/actions/runs/49737833775/job/153220087126)

## 모델별 대략적인 부하

부하 등급은 분석 크기, 입력 프레임 수, 가중치 크기와 연산 방식을 기준으로 정했습니다. 가중치 크기는 런타임 메모리와 별개이며 iPad Pro M1의 실측 FPS나 최대 메모리를 뜻하지 않습니다.

| 모델 | 입력 또는 가중치 | 상대 부하 | 앱에서 쓰는 곳 |
| --- | --- | --- | --- |
| Apple Vision · OpenCV 고속 LK | 내장 · 긴 변 720~960px | 가벼움 | 피사체 추적 |
| OpenCV 다중점·평면 | 긴 변 1440px 분석, 추가 가중치 0MB | 균형 | 고정밀·평면 추적 |
| OpenCV 입체 · XFeat | 추적 프록시와 XFeat 384px, ONNX 약 3.9MB | 보통 | 자세 변화·피사체 재획득 |
| 표준 TAPIR | 16프레임, 256×256, 9점, ONNX 약 125MB | 무거움 | 포인트 추적과 속도용 측정 |
| CoTracker3 | 16프레임, 256×256, 9점, ONNX 약 104MB | 고부하 | 포인트 추적과 속도용 측정. CC BY-NC 4.0 가중치 |
| BootsTAPIR v2 · Online BootsTAPIR | 16프레임, 256×256, 9점, ONNX 각 약 220MB | 매우 무거움 | 포인트 추적과 속도용 측정 |
| Apple Vision OCR·얼굴 | 시스템 내장 | 가벼움 | 번호판과 얼굴 |
| YuNet | 640px, ONNX 약 0.23MB | 가벼움 | 얼굴 |
| YOLOv9-T 256·384·416·512·640 | 모델당 약 7.8MB | 1~5단계 | 번호판. 타일 수가 늘면 분석 부하 증가 |
| YOLOv9-S 608 | 약 28.6MB | 6단계 | 번호판 |
| SAM 2.1 Tiny · 표준 Online TAPIR | 공식 SAM 그래프 5종 · 표준 JAX 체크포인트 | 실험 검증 | Linux 영상 추론을 검증했고 iPad 편집기 연동은 미완료 |

공식 소스 및 조건을 확인했습니다. [OpenCV](https://github.com/opencv/opencv) · [XFeat](https://github.com/verlab/accelerated_features) · [TAPIR](https://github.com/google-deepmind/tapnet) · [CoTracker3](https://github.com/facebookresearch/co-tracker) · [YuNet](https://github.com/opencv/opencv_zoo/tree/main/models/face_detection_yunet) · [번호판 모델](https://github.com/ankandrew/open-image-models) · [SAM 2.1](https://github.com/facebookresearch/sam2)

## 확장에 쓸 수 있는 프로젝트

| 기능 | 후보 | iPad 적용 시 고려할 점 |
| --- | --- | --- |
| 배경 안정화 | OpenCV `videostab` | Apache 2.0. 전역 움직임 추정, 이상점 제거, 경로 평활화. 별도 contrib 모듈 빌드가 필요 [소스](https://github.com/opencv/opencv_contrib/tree/4.x/modules/videostab) |
| 속도 변경 후 중간 프레임 | RIFE, FILM | RIFE는 MIT, FILM은 Apache 2.0 코드. 모델 가중치 조건과 모바일 런타임 변환 검증이 필요. 자체적으로 재생 속도 곡선을 결정하지 않음 [RIFE](https://github.com/hzwer/ECCV2022-RIFE) · [FILM](https://github.com/google-research/frame-interpolation) |
| 픽셀별 모션 블러 | OpenCV DIS, RAFT | DIS는 경량 밀집 옵티컬 플로우. RAFT는 신경망 기반 흐름 추정으로 GPU·메모리 요구가 큼. 흐름을 셔터 합성에 연결하고 가려짐을 처리해야 함 [DIS](https://docs.opencv.org/4.x/de/d4f/classcv_1_1DISOpticalFlow.html) · [RAFT](https://github.com/princeton-vl/RAFT) |
| 시간 평균과 렌더링 비교 | FFmpeg `tmix`, Blender Vector Blur | FFmpeg는 프레임 혼합 검증, Blender는 모션 벡터 합성 참고용. 직접 배포 시 구성별 FFmpeg 라이선스 및 Blender GPL 조건을 확인 [FFmpeg](https://ffmpeg.org/ffmpeg-filters.html#tmix) · [Blender](https://docs.blender.org/manual/en/latest/compositing/types/filter/blur/vector_blur.html) |
| 평면·영역·카메라 트래킹 | OpenCV와 Blender libmv | OpenCV는 현재 연결. Blender libmv는 별도 라이브러리 통합과 라이선스 단위 확인이 필요 [OpenCV](https://github.com/opencv/opencv) · [Blender libmv](https://github.com/blender/blender/tree/main/intern/libmv) |
| 파일 출력 | FFmpeg FFV1·MKV | 렌더링된 픽셀의 무손실 인코딩과 타임스탬프 보존을 검증할 후보 [FFV1](https://ffmpeg.org/ffmpeg-codecs.html#ffv1) |
