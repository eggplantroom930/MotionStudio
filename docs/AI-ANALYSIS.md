# MotionStudio 2.12.2 AI 분석

## 실행과 설치

[경량판 설치 ZIP](https://github.com/eggplantroom930/MotionStudio/actions/runs/49798692964/artifacts/17000186057) · [전체 모델판 설치 ZIP](https://github.com/eggplantroom930/MotionStudio/actions/runs/49798688041/artifacts/16999951963)

1. [GitHub Actions](https://github.com/eggplantroom930/MotionStudio/actions/workflows/ipados.yml)의 `MotionStudio-Install` ZIP을 풀고 SideStore의 **My Apps → +**에서 `MotionStudio.ipa`를 선택한다.
2. 기본 IPA에서 RAFT를 사용하려면 **AI 모델 관리 → RAFT Small 또는 RAFT Large → 검증된 ONNX 가져오기**에서 MotionStudio 배포본의 대응 파일을 선택한다. 앱에서 크기와 SHA-256을 모두 확인한다. 테스트용 통합 IPA는 `with_flow_ai`로 만들 수 있다.
3. 영상에서 피사체를 지정하고 **시네마틱 → 분석 품질**을 선택한다. **Custom**에서는 추적 모델과 추가 실행 순서를 지정한다. **속도 보정 → 피사체 측정 모델**에서도 RAFT를 별도로 선택할 수 있다. 속도 보정에는 기존 OpenCV Kalman, Huber와 크기 기울기 알고리즘이 적용된다.
4. 고급 분석 설정에서 결과 결합 방식, 추론 시간 제한과 완료한 모델 분석 재사용 여부를 설정한다. **분석 프리셋 관리**는 현재 설정의 기기 저장 및 JSON 가져오기·내보내기를 제공한다.

### 2.12.2 빌드 및 테스트

- 경량판과 전체 모델판을 iPadOS 17 이상 ARM64 대상으로 빌드했다. 두 macOS 러너에서 테스트 68개씩 통과했다. [경량판 빌드와 테스트](https://github.com/eggplantroom930/MotionStudio/actions/runs/49798692964/job/153424875613) · [전체 모델판 빌드와 테스트](https://github.com/eggplantroom930/MotionStudio/actions/runs/49798688041/job/153425602711)
- iPad 시뮬레이터 테스트 77개를 통과했다. CoTracker3 Offline 32는 25개 AVFoundation 프레임의 원본 PTS, 추적 성공 프레임 수 22개 이상, 최종 중심 오차 2.5 원본 px 미만 조건을 충족했다. 이 테스트는 19.05초에 실행됐다. RAFT Small과 Large의 네 프레임 쌍 양방향 추적 시험은 각각 4.28초와 16.30초에 통과했다. [iPad 시뮬레이터 테스트 로그](https://github.com/eggplantroom930/MotionStudio/actions/runs/49798688041/job/153425602711)
- 2.12.1에서는 전체 모델판의 시뮬레이터 테스트 77개 중 1개가 실패했다. 입력 종횡비 보존 후 같은 테스트가 통과했다. [이전 실패 로그](https://github.com/eggplantroom930/MotionStudio/actions/runs/49794064374/job/153409373195)

| 모델 | 실제 실행 경로 | 가중치 |
| --- | --- | --- |
| RAFT Small | ONNX Runtime CPU FP32, 256 × 256 RGB, 프레임 쌍당 12회 반복 | 4,256,773 B, 선택 설치 또는 테스트 IPA에 포함 |
| RAFT Large | ONNX Runtime CPU FP32, 256 × 256 RGB, 프레임 쌍당 16회 반복 | 21,470,844 B, 선택 설치 또는 테스트 IPA에 포함 |
| CoTracker3 Offline 16 | 공식 Meta `scaled_offline.pth`, 16프레임에 대해 양쪽 시간 문맥 사용 | 기존 선택 포함 |
| CoTracker3 Offline 32 | 같은 Meta 체크포인트로 변환한 별도 32프레임 ONNX, 긴 시간 문맥 사용 | `with_long_ai`를 켠 IPA에 포함 |
| 표준 TAPIR, BootsTAPIR v2, Online BootsTAPIR | 세 모델의 각 공식 가중치 사용, 16프레임 구간 | 기존 선택 포함 |
| XFeat | OpenCV 추적의 외형 기반 재탐색 | 기본 IPA에 포함 |
| YOLOv9-T 256/384/416/512/640, YOLOv9-S 608 | 번호판 검출, 모델별 가중치 | 기존 앱 내 다운로드 |
| YuNet | 얼굴 검출 | 기존 앱 내 다운로드 |

Level 1은 OpenCV 고속 LK, Level 2는 OpenCV 고정밀, Level 3은 OpenCV 입체 피사체 추적, Level 4는 CoTracker3 Offline 16을 실행한다. Level 5는 CoTracker3 Offline 16과 표준 TAPIR을, Level 6은 CoTracker3 Offline 16·BootsTAPIR v2·RAFT Large를 실행한다. Level 7은 CoTracker3 Offline 32·BootsTAPIR v2·표준 TAPIR·RAFT Large·XFeat 복귀 추적을 실행한다. 필요한 모델이 없으면 화면에 모델명을 표시하고 실행을 비활성화한다.

16프레임판과 32프레임판은 같은 공식 가중치를 사용하며 입력 문맥 길이가 다르다. 둘 다 구간을 겹쳐서 분석한다. 32프레임판의 영상 입력 버퍼는 24MiB다. ORT 중간 텐서와 모델 메모리는 별도로 사용된다. 32프레임판 설치에도 [CoTracker3 비상업용 가중치 조건](../ThirdParty/CoTracker-LICENSE.md)이 적용된다.

2.12.1에서는 직사각형 영상을 정사각형으로 늘인 뒤 회전과 확대를 추정하여 320 × 208 검증 영상의 뒤쪽 9프레임이 누락됐다. 2.12.2는 원본 종횡비를 유지한 채 256 × 256 모델 입력을 만들고, 좌표를 원본에 되돌릴 때 모델 입력의 여백을 제외한다. 같은 Linux 시험과 신뢰도 기준으로 24프레임을 모두 추적했고, 최대 중심 오차는 0.304 원본 px였다. [원인 재현 및 보정 비교 로그](https://github.com/eggplantroom930/MotionStudio/actions/runs/49798274357/job/153423400228)

| CoTracker3 Offline Linux 결과 | 16프레임 | 32프레임 |
| --- | ---: | ---: |
| 변환된 ONNX | 104,349,151 B | 104,392,351 B |
| 합성 이동 중앙 오차 | 0.351 px | 0.372 px |
| 잠시 가린 뒤 중앙 오차 | 0.399 px | 0.423 px |
| 합성 이동 추론 1회 | 5.44초 | 8.84초 |
| 변환과 검증 프로세스 최대 RSS | 1.99 GiB | 3.46 GiB |

두 모델에 입력한 영상 길이가 다르므로 실제 영상에서의 성능 비교에는 별도 평가가 필요하다. 32프레임 변환에서 공식 PyTorch 대비 최대 좌표 차이는 0.000046px이었다. [16프레임 모델 검증](https://github.com/eggplantroom930/MotionStudio/actions/runs/49792465656/job/153403313061) · [32프레임 모델 검증](https://github.com/eggplantroom930/MotionStudio/actions/runs/49792465656/job/153403313772)

RAFT는 두 프레임만 유지한다. 피사체 내부 9개 지점의 서브픽셀 이동을 읽고 역방향 이동과 합이 크게 어긋나는 점을 제거한다. 강건한 유사 변환으로 위치·회전·크기 변화를 추정하고 원본 인코딩 좌표와 PTS로 저장한다. 단독 RAFT에서 충분한 대응점을 얻지 못하면 실패로 표시한다. 장기 재식별에는 기존 XFeat 또는 다른 시계열 추적을 사용할 수 있다.

복합 실행은 한 번에 한 모델을 메모리에 올린다. 후보의 위치·크기를 확인해 지지하는 결과를 선택하고 가중 평균, 중앙 후보 또는 순서 우선 방식으로 결합한다. 합의가 부족한 프레임은 누락으로 기록한다. 비교 화면에 추적 프레임 수, 모델별 시간, 불일치 프레임 이동 기능을 표시한다. X·Y 위치와 신뢰도 그래프의 점을 탭하면 원본 프레임으로 이동한다. 그래프에 모델당 약 120개 점을 저장한다. 기존 카메라·배경 안정화와 최종 렌더러를 통해 결합 결과를 사용한다. 저장을 켜면 완료된 모델의 좌표만 프로젝트에 저장한다. 중단 시 실행 중이었던 모델부터 다시 계산한다.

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

두 시험은 합성 정답을 사용했다. 같은 5프레임에서 기존 OpenCV 고정밀의 최종 중심 오차는 0.04 원본 px였고, Linux 네이티브 경로에서 0.15초가 걸렸다. 이 짧은 영상에서는 기존 OpenCV 결과가 더 정확했다. iPad M1의 속도·메모리·발열 및 실제 차량 영상 정확도는 별도 실측이 필요하다.

## 지원 상태와 남은 검증

앱의 **AI 모델 관리 → 연구 후보와 지원 상태**에 사용자가 요청한 모델군을 등록했다. 후보는 실행 선택기에서 제외한다. 확인한 공식 저장소, 코드 라이선스와 각 분야의 기술적 검증 범위를 [모델 후보 조사](AI-CANDIDATES.md)에 기록했다.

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
