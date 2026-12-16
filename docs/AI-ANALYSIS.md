# MotionStudio 2.12 AI 분석

## 실행과 설치

1. [GitHub Actions](https://github.com/eggplantroom930/MotionStudio/actions/workflows/ipados.yml)의 `MotionStudio-Install` ZIP을 풀고 SideStore의 **My Apps → +**에서 `MotionStudio.ipa`를 선택한다.
2. 기본 IPA에서 RAFT를 사용하려면 **AI 모델 관리 → RAFT Small 또는 RAFT Large → 검증된 ONNX 가져오기**에서 MotionStudio 배포본의 대응 파일을 선택한다. 앱에서 크기와 SHA-256을 모두 확인한다. 테스트용 통합 IPA는 `with_flow_ai`로 만들 수 있다.
3. 영상에서 피사체를 지정하고 **시네마틱 → 분석 품질**을 선택한다. **Custom**에서는 추적 모델과 추가 실행 순서를 지정한다. **속도 보정 → 피사체 측정 모델**에서도 RAFT를 별도로 선택할 수 있다. 속도 보정에는 기존 OpenCV Kalman, Huber와 크기 기울기 알고리즘이 적용된다.
4. 고급 분석 설정에서 결과 결합 방식, 추론 시간 제한과 완료한 모델 분석 재사용 여부를 설정한다. **분석 프리셋 관리**는 현재 설정의 기기 저장 및 JSON 가져오기·내보내기를 제공한다.

| 모델 | 실제 실행 경로 | 가중치 |
| --- | --- | --- |
| RAFT Small | ONNX Runtime CPU FP32, 256 × 256 RGB, 프레임 쌍당 12회 반복 | 4,256,773 B, 선택 설치 또는 테스트 IPA에 포함 |
| RAFT Large | ONNX Runtime CPU FP32, 256 × 256 RGB, 프레임 쌍당 16회 반복 | 21,470,844 B, 선택 설치 또는 테스트 IPA에 포함 |
| CoTracker3 Offline | 공식 Meta `scaled_offline.pth`, 16프레임에 대해 양쪽 시간 문맥 사용 | 기존 선택 포함 |
| 표준 TAPIR, BootsTAPIR v2, Online BootsTAPIR | 세 모델의 각 공식 가중치 사용, 16프레임 구간 | 기존 선택 포함 |
| XFeat | OpenCV 추적의 외형 기반 재탐색 | 기본 IPA에 포함 |
| YOLOv9-T 256/384/416/512/640, YOLOv9-S 608 | 번호판 검출, 모델별 가중치 | 기존 앱 내 다운로드 |
| YuNet | 얼굴 검출 | 기존 앱 내 다운로드 |

Level 1은 OpenCV 고속 LK, Level 2는 OpenCV 고정밀, Level 3은 OpenCV 입체 피사체 추적, Level 4는 CoTracker3 Offline을 실행한다. Level 5는 CoTracker3 Offline과 표준 TAPIR을, Level 6은 CoTracker3 Offline·BootsTAPIR v2·RAFT Large를, Level 7은 Level 6에 표준 TAPIR과 XFeat 복귀 추적을 더해 실행한다. 필요한 모델이 없으면 화면에 모델명을 표시하고 실행을 비활성화한다.

RAFT는 두 프레임만 유지한다. 피사체 내부 9개 지점의 서브픽셀 이동을 읽고 역방향 이동과 합이 크게 어긋나는 점을 제거한다. 강건한 유사 변환으로 위치·회전·크기 변화를 추정하고 원본 인코딩 좌표와 PTS로 저장한다. 단독 RAFT에서 충분한 대응점을 얻지 못하면 실패로 표시한다. 장기 재식별에는 기존 XFeat 또는 다른 시계열 추적을 사용할 수 있다.

복합 실행은 한 번에 한 모델을 메모리에 올린다. 후보의 위치·크기를 확인해 지지하는 결과를 선택하고 가중 평균, 중앙 후보 또는 순서 우선 방식으로 결합한다. 합의가 부족한 프레임은 누락으로 기록한다. 비교 화면에 추적 프레임 수, 모델별 시간과 불일치 프레임 이동 기능을 표시한다. 기존 카메라·배경 안정화와 최종 렌더러를 통해 결합 결과를 사용한다. 저장을 켜면 완료된 모델의 좌표만 프로젝트에 저장한다. 중단 시 실행 중이었던 모델부터 다시 계산한다.

## RAFT 재현 및 검증

연구 환경과 앱 사이에 원본 영상 전송은 없다. 원본과 최종 출력에 기존 렌더링·보존 검증을 유지하며 분석 프록시는 256 × 256이다.

```sh
python -m pip install torch==2.7.1+cpu torchvision==0.22.1+cpu --index-url https://download.pytorch.org/whl/cpu
python -m pip install numpy==1.26.4 onnx==1.18.0 onnxruntime==1.22.0 pillow==11.2.1
curl -fLO https://download.pytorch.org/models/raft_small_C_T_V1-ad48884c.pth
curl -fLO https://download.pytorch.org/models/raft_large_C_T_SKHT_V2-ff5fadd5.pth
python scripts/ai/export-raft.py raft-small --weights raft_small_C_T_V1-ad48884c.pth --out build/ai-models
python scripts/ai/export-raft.py raft-large --weights raft_large_C_T_SKHT_V2-ff5fadd5.pth --out build/ai-models
```

빌드는 원본 체크포인트 SHA-256을 고정하고, 변환 그래프를 PyTorch 추론과 비교하고, 생성된 파일의 SHA-256을 기록한다. 호스트 CPU에 따른 변환 상수의 미세한 차이로 ONNX 바이트 해시가 달라질 수 있다. 파일 가져오기는 앱의 목록에 고정한 MotionStudio 배포본만 받는다.

| Linux 시험 | RAFT Small | RAFT Large |
| --- | ---: | ---: |
| 합성 이동의 밀집 흐름 중앙 오차 | 0.154 px | 0.032 px |
| PyTorch와 ONNX의 최대 출력 차이 | 0.000017 px | 0.000065 px |
| ONNX CPU 정방향 1회 | 0.368초 | 1.038초 |
| 변환 및 검증 프로세스 최대 RSS | 443 MiB | 540 MiB |
| C++ 브리지에서 영상 4쌍 양방향 분석 후 최종 중심 오차 | 2.73 원본 px | 1.14 원본 px |
| C++ 영상 시험 총 시간, 로딩 포함 | 3.41초 | 11.19초 |
| C++ 브리지 모델 로딩, 독립 프로세스 | 0.194초 | 0.420초 |
| C++ 브리지 첫 정방향 추론, ONNX Runtime 1.24.2 | 0.553초 | 1.479초 |
| C++ 브리지 첫 추론 프로세스 최대 RSS | 87 MiB | 127 MiB |

두 시험은 합성 정답을 사용했다. iPad M1의 속도·메모리·발열 및 실제 차량 영상 정확도는 별도 실측이 필요하다.

## 지원 상태와 남은 검증

앱의 **AI 모델 관리 → 연구 후보와 지원 상태**에 사용자가 요청한 모델군을 등록했다. 후보는 실행 선택기에서 제외한다. 모델별 체크포인트·라이선스가 아직 검증되지 않은 경우 배포하지 않는다.

| 확인한 upstream | 확인 내용 및 현재 제한 |
| --- | --- |
| [TAPNext, BootsTAPNext, TAPNext++](https://github.com/google-deepmind/tapnet/tree/ceedd60bb9f6c9f7c74796e4445aff6c6ddf7c9b) | 공식 README의 체크포인트와 Apache 2.0 코드·가중치 표시를 확인했다. Cloud 직접 요청은 HTTP 403이었고 GitHub Actions에서 TAPNext++ 256의 공식 가중치와 영상 추론을 확인했다. iPad 추론에는 순환 상태 변환과 검증이 필요하다. |
| [CoTracker3 Online](https://github.com/facebookresearch/co-tracker/tree/82e02e8029753ad4ef13cf06be7f4fc5facdda4d) | 별도 `scaled_online.pth` 및 모델 코드가 공개됐다. Hugging Face 직접 요청은 Cloud HTTP 403이었다. 이어지는 구간 사이의 온라인 상태 전달을 구현해야 한다. |
| [SAM 2.1](https://github.com/facebookresearch/sam2/tree/2b90b9f5ceec907a1c18123530e92e794ad901a4) | Tiny의 CPU 영상 추론과 실험적 ONNX 그래프는 이전 연구에서 검증했다. iPad에서 여러 그래프의 상태 전달과 마스크 렌더러 연동이 남아 있다. Small·Base+·Large의 앱 변환은 진행하지 않았다. |
| [SAM 3 및 SAM 3.1](https://github.com/facebookresearch/sam3) | 공식 SAM 3.1 Object Multiplex 릴리스, SAM License 및 가중치 접근 승인을 확인했다. 앱에서 다운로드·추론할 수 없다. |
| [Depth Anything V2](https://github.com/DepthAnything/Depth-Anything-V2) | 공식 문서에서 Small은 Apache 2.0, Base·Large·Giant는 CC BY-NC 4.0으로 표시한다. Giant는 가중치 표에서 Coming soon이다. |
| 다른 등록 후보 | 모델별 포팅 및 검증을 시작하지 않았다. 마스크 상태, 3D 위치/깊이와 보정값, 프레임 보간이나 영상 복원에 필요한 입출력 의미가 기존 추적 경로와 다르다. |

이번 버전에는 RTX 외부 서버 연결, 3D 카메라 솔브, AI 보간, AI 영상 복원, RAFT 기반 배경 움직임 추정이 포함되어 있지 않다. 재개는 모델 단계 단위이며 앱 종료 시 실행 중인 추론의 내부 상태를 저장하지 않는다. 6000 × 4000 내보내기와 10비트/HDR의 신규 기기 검증은 진행하지 않았다. 기존 지원 범위는 [README](../README.md)에 기록했다.

### TAPNext++ 256 PyTorch 연구 시험

공식 파일은 2,532,282,370바이트였다. GitHub Actions Linux에서 순환 상태를 유지하며 합성 영상 12프레임과 세 지점을 추적했다. 중앙 위치 오차는 0.163px, 첫 프레임은 2.236초, 다음 프레임 평균은 1.984초, 프로세스 최대 RSS는 약 3.63GiB였다. `scripts/ai/verify-tapnextpp.py`는 CUDA를 지원하는 Linux PyTorch 환경에서 `--device cuda`를 받을 수 있다. CUDA 실측과 앱 연결은 진행하지 않았다. [CPU 실행 로그](https://github.com/eggplantroom930/MotionStudio/actions/runs/49758382559/job/153286832585)
