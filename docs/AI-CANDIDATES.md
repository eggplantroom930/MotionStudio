# MotionStudio 모델 후보 조사

이 표의 라이선스는 GitHub 저장소가 보고하는 코드 라이선스다. 가중치와 학습 데이터 조건은 모델별로 확인한 뒤 배포한다. 저장소가 SPDX 식별자를 제공하지 않은 항목은 개별 라이선스 파일을 확인해야 한다. 실제 앱 실행과 Linux에서 검증한 모델은 [구현 및 검증 보고서](AI-ANALYSIS.md)에 기록한다.

| 분야 | 공식 저장소와 코드 라이선스 | 남은 작업 |
| --- | --- | --- |
| 점 추적 | [AllTracker](https://github.com/aharley/alltracker) MIT, [Track-On](https://github.com/gorkaydemir/track_on) MIT, [DELTA](https://github.com/snap-research/DELTA_densetrack3d) 개별 확인 | 모델별 영상 상태, 입력 길이, 가려짐 신뢰도 및 3D 출력 검증 |
| 영상 마스크 | [EdgeTAM](https://github.com/facebookresearch/EdgeTAM) Apache 2.0, [Cutie](https://github.com/hkchengrex/Cutie) MIT, [XMem](https://github.com/hkchengrex/XMem) MIT | 중간 프레임 메모리와 원본 좌표 마스크를 편집·출력에 연결 |
| 텍스트 입력 객체 감지 | [Grounding DINO](https://github.com/IDEA-Research/GroundingDINO) Apache 2.0 | 토크나이저, 클래스 출력, 한국어 표현 및 차량 부품 라벨 검증 |
| 밀집 움직임 | [SEA-RAFT](https://github.com/princeton-vl/SEA-RAFT) BSD 3-Clause, [FlowFormer](https://github.com/drinkingcoder/FlowFormer-Official) Apache 2.0, [UniMatch](https://github.com/autonomousvision/unimatch) MIT | 체크포인트의 모델별 전처리와 양방향 흐름을 RAFT와 대조 |
| 재탐색 특징 | [LightGlue](https://github.com/cvg/LightGlue) Apache 2.0, [EfficientLoFTR](https://github.com/zju3dv/EfficientLoFTR) 개별 확인, [RoMa](https://github.com/Parskatt/RoMa) MIT | 매처와 특징 추출 모델의 지원 조합 및 객체 재식별 검증 |
| 깊이 | [Depth Anything 3](https://github.com/ByteDance-Seed/Depth-Anything-3) Apache 2.0, [Video Depth Anything](https://github.com/DepthAnything/Video-Depth-Anything) Apache 2.0 | 상대 깊이 보정, 모델에 따른 거리 단위와 프레임 간 일관성 검증 |
| 카메라 위치 | [VGGT](https://github.com/facebookresearch/vggt) 개별 확인, [COLMAP](https://github.com/colmap/colmap) 개별 확인, [DPVO](https://github.com/princeton-vl/DPVO) MIT, [MASt3R-SLAM](https://github.com/rmurai0610/MASt3R-SLAM) 개별 확인 | 동적 객체 분리, 내부 파라미터 추정, 실제 거리 보정과 재투영 시험 |
| 프레임 보간 | [RIFE](https://github.com/hzwer/ECCV2022-RIFE) MIT, [FILM](https://github.com/google-research/frame-interpolation) Apache 2.0, [AMT](https://github.com/MCG-NKU/AMT) 개별 확인, [GIMM-VFI](https://github.com/GSeanCDAT/GIMM-VFI) 개별 확인 | 속도 곡선과의 시간 매핑, 장면 전환 제한과 오디오 동기 시험 |
| 복원 | [Real-ESRGAN](https://github.com/xinntao/Real-ESRGAN) BSD 3-Clause, [NAFNet](https://github.com/megvii-research/NAFNet) 개별 확인 | 분석 전처리와 최종 출력 경로의 메모리 및 색 관리 검증 |
| 다중 객체 | [ByteTrack](https://github.com/ifzhang/ByteTrack) MIT, [RF-DETR](https://github.com/roboflow/rf-detr) Apache 2.0 | 번호판·차량별 감지 결과, 장면 전환과 객체 ID 유지 시험 |

공개 벤치마크 후보는 [TAP-Vid](https://tapvid.github.io/), [TAPVid-3D](https://tapvid3d.github.io/), [DAVIS](https://davischallenge.org/), [Sintel](http://sintel.is.tue.mpg.de/), [KITTI](https://www.cvlibs.net/datasets/kitti/), [TUM RGB-D](https://cvg.cit.tum.de/data/datasets/rgbd-dataset)다. 이번 비교는 정답이 정해진 저장소의 합성 영상과 Linux·iPad 시뮬레이터 검증을 사용한다.
