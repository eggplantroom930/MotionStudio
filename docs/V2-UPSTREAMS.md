# MotionStudio V2 업스트림 검토

## V2 첫 단계

OpenCV 4.12.0의 공식 소스에서 core, imgproc, video, calib3d, features2d, flann 모듈을 빌드합니다. Objective-C++ 브리지가 BGRA Core Video 버퍼를 콜백 동안 잠그고, C++ 엔진에 바이트와 stride를 전달합니다. 프레임 시간과 원본 좌표계는 Swift의 기존 디코더와 타임라인을 사용합니다.

| 모드 | 구현 | 결과 |
| --- | --- | --- |
| 기존 Vision | 기존 Vision 시퀀스 요청 | 위치·상자·신뢰도. 기본 선택 |
| OpenCV 고속 | 여러 코너의 피라미드 LK, 역방향 오차 검사, 부분 아핀 RANSAC | 원본 위치·회전·스케일·유효점과 재투영 오차 |
| OpenCV 고정밀 다중점 | 더 큰 프록시, 더 많은 점, 더 엄격한 역방향 검사, ORB 재탐색 | 기준 ROI에 대응시키고 살아 있는 점을 유지하며 필요할 때 특징을 보충 |
| OpenCV 평면 | 다중점 LK과 역방향 검사, 호모그래피 RANSAC, ORB 재탐색 | 원본 래스터 기준 네 꼭짓점을 JSON에 기록 |

정방향 타임라인 추적 중 각 프레임 쌍에서 LK를 양방향으로 검증합니다. 고정밀·평면 모드는 LK가 실패한 현재 프레임에서 기준 패턴을 재탐색합니다. 유효한 변환이 없으면 기존 실패 지점과 수동 재추적 흐름을 사용합니다. 역방향 타임라인 실행과 여러 개의 독립 타깃 편집은 후속 단계입니다. 현재 영상 보정에는 추정한 위치 이동을 사용합니다. 회전·스케일·원근 모션을 적용하는 렌더링은 후속 작업입니다.

## 직접 조사한 업스트림

| 업스트림 및 조사 기준 | 확인 내용 | 이식 범위 및 상태 |
| --- | --- | --- |
| [OpenCV 4.12.0](https://github.com/opencv/opencv/tree/49486f61fb25722cbcf586b7f4320921d46fb38e) · [contrib 4.12.0](https://github.com/opencv/opencv_contrib/tree/d943e1d61c8bc556a13783e1546ee7c1a9e0b1cf) | `modules/video`의 LK와 ECC, `features2d`의 ORB/SIFT·매칭, `calib3d`의 아핀·호모그래피 및 RANSAC, contrib `modules/tracking`의 CSRT/KCF | LK·ORB·특징점 매칭·아핀·호모그래피를 사용합니다. ECC·SIFT 비교는 후속이며 CSRT/KCF에는 contrib tracking·plot 및 비디오 모듈이 필요합니다. |
| [Blender LibMV](https://github.com/blender/blender/tree/353a351c3e3f6f25e3f13efb9609c75a44f23aa5/intern/libmv) · [독립 LibMV](https://github.com/libmv/libmv/tree/8040c0f6fa8e03547fd4fbfdfaf6d8ffd5d1988b) | Blender의 `libmv/tracking/track_region.h`에 translation, rotation, scale, homography 모드가 있습니다. `autotrack`은 마커와 프레임 접근을 연결하고 `simple_pipeline`은 재구성과 카메라 솔빙을 담당합니다. 독립 저장소에서는 `src/libmv/correspondence/planar_tracker.cc`와 `multiview/bundle.cc`를 확인했습니다. | MIT 헤더가 있는 LibMV 원본 파일을 단독 추출하는 경로가 후보입니다. Blender의 GPL CMake 및 `libmv-capi` 래퍼와 분리하고 Ceres·Eigen·gflags·glog 의존성을 고정한 뒤 정적 ARM64 빌드와 수치 비교가 필요합니다. |
| [Natron](https://github.com/NatronGitHub/Natron/tree/c4e3f08cb8146d86df9655b37c7561203005a0f2) | `Engine/TrackerContext.cpp`의 Stabilize/Match Move 분기, `TrackMarker.cpp`의 시간별 중심·오차 키프레임, `TrackerContextPrivate`와 `TrackerFrameAccessor`의 스케줄링·실패 처리 경계를 확인했습니다. `libs/libmv/README.Natron`은 Blender MIT 트래커를 통해 AutoTrack/FrameAccessor를 쓰고 카메라 솔버는 쓰지 않는다고 명시합니다. | Qt·Knob·OFX에 의존하는 GPL 트래커 노드의 코드는 가져오지 않았습니다. 소스 재사용 시 전체 배포 라이선스 검토가 필요합니다. |
| [TAPNet / TAPIR / TAPNext++](https://github.com/google-deepmind/tapnet/tree/ceedd60bb9f6c9f7c74796e4445aff6c6ddf7c9b) | 오프라인/순차 TAPIR와 JAX·PyTorch 구현, TAPNext++의 긴 시퀀스 체크포인트와 가려짐·재탐색 평가를 확인했습니다. 저장소 코드 라이선스는 Apache-2.0입니다. | PyTorch TAPIR 고정 크기 추론부터 후보로 삼고, TAPNext++는 상태 전달 연산과 모델별 체크포인트 이용 조건을 별도로 확인합니다. Core ML 변환·아이패드 추론·메모리·속도는 측정 전입니다. |
| [CoTracker](https://github.com/facebookresearch/co-tracker/tree/82e02e8029753ad4ef13cf06be7f4fc5facdda4d) | CoTracker3 온라인·오프라인 구현과 별도의 Hugging Face 체크포인트를 확인했습니다. 주 코드의 `LICENSE.md`는 CC BY-NC 4.0이며 일부 외부 코드는 별도 조건입니다. | 온라인·윈도우 모델은 메모리 평가 후보입니다. 소스와 가중치 이용 조건 확인, Core ML 또는 기기 호환 런타임에서 모델 변환과 추론 검증이 필요합니다. |
| [FFmpeg n7.1.2](https://github.com/FFmpeg/FFmpeg/tree/f893221c8d89cb798b829bebe71d55e1a3f242fd) | `libavcodec` FFV1, `libavformat` Matroska/MOV, 프레임·플레인 비트 심도와 PTS를 조사했습니다. HLG/PQ와 마스터링·콘텐츠 광량의 프레임·패킷 부가 데이터는 별도로 전달해야 합니다. | iPadOS 정적 통합은 별도 단계입니다. LGPL 빌드에서 GPL·nonfree를 제외하고, SideStore 배포용 앱이 정적 링크할 때 필요한 소스·재링크 방법을 함께 결정합니다. MKV 시간 단위로 원본의 유리수 PTS가 표현되는지 검사하고 변환이 불가하면 이 사실을 표시합니다. |

## 검증과 업데이트

- 합성 픽스처의 중심·회전·스케일 정답은 `scripts/generate-tracking-fixture.py`에 있습니다. 기존 Vision과 OpenCV를 동일 MP4, 시작 시각, 선택 영역에서 실행합니다. 보고서는 추적 성공 프레임, 위치 RMS, 최종 위치 오차, 가능한 회전·스케일 오차, 디코딩과 프록시 포함 처리 시간, 테스트 프로세스 전체의 최고 RSS를 기록합니다. 별도 픽스처는 인덱스 13의 첫 완전 가림을 실패로 기록하는지 검증합니다.
- Linux에서 Blender의 MIT `TrackRegion`과 관련 이미지·수치 연산 소스만 분리해 Ceres 2.2, glog, Blender가 지정한 Eigen 커밋 `8a1083e9bf41b91fdea6546681f806154efdc25a`로 빌드했습니다. Eigen 3.4에서는 `jacobiSvd` API 차이로 컴파일이 실패했습니다. 320×208 합성 영상에서 첫 프레임을 기준으로 고정한 구성은 프레임 18에서 기준 상관도 0.6에 못 미쳤습니다. 직전 성공 프레임과 영역을 기준으로 사용한 구성은 25/25프레임, 중심 RMS 0.180픽셀, 추적 호출 평균 14.6ms를 기록했습니다. 앱 링크·ARM64·카메라 솔브는 추가 검증이 필요합니다.
- Linux FFmpeg 7.1.5의 6000×4000 30FPS 10비트 FFV1/MKV 검사는 6프레임의 인코딩 전후 디코딩 픽셀 SHA-256이 모두 일치했습니다. 입력 PTS는 `1/61440` 시간 단위, MKV 출력은 `1/1000`이며 프레임별 차이는 최대 1/3ms였습니다. 이 검사는 컨테이너 시간 단위의 영향을 보여 주며, 앱의 디코딩·추적·렌더링 경로는 포함하지 않았습니다.
- Linux에서 OpenCV 공식 실영상 샘플 `samples/data/vtest.avi`의 첫 46프레임을 브리지에 전달했습니다. 좌상단 원점 `(252, 218, 30, 90)` 보행자 영역에서 고속 모드는 마지막 프레임까지 보행자를 따라갔고, 고정밀 모드는 인덱스 13에서 실패했습니다. 평면 모드는 인덱스 15부터 보행자 중심에서 벗어났습니다. 이 육안 검사는 참조 좌표가 있는 정량 평가나 Vision 비교와 별개입니다. [공식 테스트 영상](https://github.com/opencv/opencv/blob/49486f61fb25722cbcf586b7f4320921d46fb38e/samples/data/vtest.avi)
- iPad 실기기에서는 동일 촬영 영상과 가려짐 장면을 사용해 반복 실행합니다. 처리 시간과 메모리는 엔진별 실행을 분리해 기록합니다. 앱 안정성·배터리·발열, 6000×4000 30FPS 및 렌더러를 포함한 FFV1 왕복은 별도 검증 항목입니다.
- OpenCV 갱신 시 공식 태그가 가리키는 커밋과 소스 아카이브 SHA-256을 `ThirdParty/opencv.version`에서 갱신합니다. 라이선스 파일과 CMake 모듈·외부 의존성 변경을 확인한 뒤 장치 빌드, 기존 앱 테스트와 동일 영상 비교를 통과시킵니다.
- 소스 정밀 보정용 ROI, Metal 렌더링, FFV1과 PNG/TIFF 출력은 후속 단계입니다. 현재 호환 영상 출력은 V1의 원본 해상도·프레임 시각·색 형식 검증을 사용합니다.
