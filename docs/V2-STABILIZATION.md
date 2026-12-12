# 영상 안정화 검토

## 앱에 연결된 분석

일반 영상 안정화는 원본 영상의 표시 시각에 맞춰 최대 512픽셀 프록시를 읽습니다. 기존 OpenCV 4.12.0의 `phaseCorrelate`로 연속 프레임의 X/Y 이동을 구하고, 낮은 상관도나 큰 변화가 검출되면 새 구간으로 분리합니다. 각 구간의 카메라 경로를 시간축에서 평활화하여 느린 패닝을 유지하고 프레임 사이의 떨림을 줄입니다. 보정 강도와 줌 여유 활용을 미리보기와 렌더링에 같은 방식으로 적용합니다. 이 경로에는 회전, 원근 움직임, 롤링 셔터 보정이 포함되어 있지 않습니다.

## OpenCV videostab 검토

- OpenCV contrib 4.12.0 커밋 `d943e1d61c8bc556a13783e1546ee7c1a9e0b1cf`에서 동작을 확인했습니다. 모듈의 필수 의존성은 `imgproc`, `features2d`, `video`, `photo`, `calib3d`입니다. CUDA 및 `videoio`는 선택 사항입니다. `KeypointBasedMotionEstimator`와 `MotionEstimatorRansacL2`가 프레임 간 움직임을 추정하고, `GaussianMotionFilter`가 움직임 경로를 평활화합니다. [공식 소스](https://github.com/opencv/opencv_contrib/tree/d943e1d61c8bc556a13783e1546ee7c1a9e0b1cf/modules/videostab)
- Linux에서 공식 모듈의 `global_motion.cpp`, `motion_stabilizing.cpp`, `optical_flow.cpp`, `outlier_rejection.cpp`를 수정 없이 기존 OpenCV 정적 라이브러리에 연결했습니다. `camera-shake.mp4`의 288×160 합성 영상 60프레임으로 두 이동 추정기를 비교했습니다. 두 방식 모두 59/59개 이동을 계산했습니다.

| 방식 | 프레임 사이 이동량 RMS 오차 | 추정 호출 평균 시간 |
| --- | --- | --- |
| 현재 앱의 위상 상관 | 0.045px | 1.08ms |
| videostab 특징점·RANSAC | 0.005px | 7.23ms |

위 숫자는 같은 Linux 환경의 단일 합성 영상에서 측정했습니다. videostab의 가우시안 평활화 적용 후 중간 40프레임의 남은 흔들림 RMS는 0.064px였습니다. 실제 영상에서 전경이 크게 움직이거나 카메라가 회전하는 경우의 정확도, 긴 영상의 메모리 비용과 iPad ARM64 성능을 비교한 뒤 앱 연결 여부를 결정합니다.
