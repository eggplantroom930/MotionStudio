# MotionStudio

iPad의 GitHub와 Codex 웹에서 관리하는 VRChat 월드 CI입니다. GitHub Actions의 `VRChat World`가 Windows 러너에서 Unity와 VRChat SDK를 설치하고 검사, 빌드, 비공개 업로드를 수행합니다.

## iPad에서 첫 실행

1. GitHub의 **Settings → Environments**에서 `vrchat-ci`를 만들고 기본 브랜치 `main`에 배포를 허용합니다. 같은 환경에 아래 Secrets를 추가합니다. 값은 GitHub Secrets 입력창에만 넣습니다.
2. 이 워크플로가 기본 브랜치에 반영되면 **Actions → VRChat World → Run workflow**에서 `smoke`, `StandaloneWindows64`, `build`를 선택합니다. 공식 Worlds 템플릿에 바닥, 조명, 스폰 지점이 있는 테스트 씬을 생성하고, VRCLI의 SDK 검증을 거쳐 `world.vrcw`를 빌드합니다. `check`는 검증만 수행합니다.
3. 실행의 **Summary**와 **Artifacts**에서 상태, Unity 및 VRCLI 로그, 테스트 번들을 확인합니다. Android 및 iOS는 같은 메뉴에서 플랫폼을 바꿔 검사합니다.
4. iPad의 VRChat 앱에서 플레이하려면 먼저 iOS `build`가 통과해야 합니다. 이후 `smoke`, `iOS`, `deploy-new`를 선택하고 업로드 동의 항목을 확인합니다. 결과의 비공개 월드 링크를 열어 소유 계정으로 입장합니다. `world.vrcw`는 Unity SDK 검증 산출물이며, GitHub에서 다운로드한 파일을 iPad 앱에 직접 설치하는 단계는 없습니다. [VRChat iOS 콘텐츠 문서](https://creators.vrchat.com/platforms/ios/setting-up-unity-for-creating-ios-content/)
5. 새 월드의 `wrld_…`를 Actions 변수 `VRCHAT_SMOKE_BLUEPRINT_ID`에 저장합니다. 이후 `deploy-existing`으로 같은 ID에 플랫폼을 추가하거나 업데이트합니다. 신규 생성 이후 서버 확인만 실패했다면 **VRChat의 월드 목록**에서 먼저 생성 여부를 확인하고 이미 만들어진 ID를 사용합니다.

### Actions Secrets

| 이름 | 값 |
| --- | --- |
| `UNITY_SERIAL` | 일회성 빌드 머신에서 활성화할 수 있는 Unity 시리얼 |
| `UNITY_EMAIL`, `UNITY_PASSWORD` | 해당 시리얼에 권한이 있는 Unity 계정 |
| `VRCHAT_USERNAME`, `VRCHAT_PASSWORD` | 월드 업로드 권한이 있는 VRChat 계정 |
| `VRCHAT_TOTP_SECRET` | VRChat 인증 앱을 설정할 때 받은 Base32 시드 |

Unity는 시리얼 기반 명령행 인증을 사용하고 작업 종료 시 라이선스 반환을 시도합니다. Unity Personal의 계정 로그인만으로는 이 호스팅 러너의 활성화 경로를 사용할 수 없습니다. VRCLI의 `check`와 `build`도 SDK 세션을 초기화하므로 VRChat 계정이 필요합니다. 계정은 월드 업로드 권한(일반적으로 New User 이상)이 있어야 합니다. 일회용 6자리 번호 대신 TOTP 설정 시드를 사용합니다. GitHub 호스팅 IP에서 로그인과 2FA가 실제로 통과하는지는 첫 실행 로그의 인증 단계에서 확인합니다. [Unity 명령행 라이선스 활성화](https://docs.unity3d.com/2022.3/Documentation/Manual/ManagingYourUnityLicense.html) · [VRCLI CI 인증](https://github.com/kibalab/VRCLI/tree/v0.20.0#use-it-in-ci-or-scripts)

## 기존 월드 연결

테스트 월드 실행이 통과하면 동일 저장소에 Unity 프로젝트의 `Assets`, `Packages`, `ProjectSettings`를 추가합니다. `.meta` 파일과 VPM 매니페스트를 포함합니다. 프로젝트를 다른 저장소에서 가져오는 경우 Codex에서 옮길 수 있습니다. Actions의 기존 프로젝트 체크아웃에서는 Git LFS를 활성화합니다.

| Actions 변수 | 값 |
| --- | --- |
| `VRCHAT_PROJECT_PATH` | 저장소 기준 Unity 프로젝트 경로. 루트는 `.` |
| `VRCHAT_SCENE_PATH` | Unity 프로젝트 기준 씬 경로. 예를 들어 `Assets/Scenes/Main.unity` |
| `VRCHAT_BLUEPRINT_ID` | 기존 비공개 월드의 `wrld_…` ID |
| `VRCHAT_VPM_REPOS` | 필요한 외부 VPM 인덱스 HTTPS URL을 한 줄에 하나씩 기입 |
| `VRCHAT_AI_USAGE_TAGS` | 해당하는 태그를 쉼표로 구분. `ai_assets`, `ai_code`, `ai_other` 또는 단독 `ai_none` |
| `VRCHAT_AI_USAGE_DETAILS` | 선택 항목의 설명. 선택 사항이며 최대 512자 |

씬의 `PipelineManager` ID와 설정한 ID가 일치해야 합니다. `existing`의 `check`와 `build`를 먼저 실행한 뒤 `deploy-existing`을 선택합니다. 업로드는 로그인 계정이 소유한 비공개 월드로 제한되며, 등록한 AI 태그를 저장한 뒤 같은 ID의 플랫폼 번들을 갱신합니다. 테스트 월드의 AI 표시는 AI 도움을 받은 도구, 테스트 및 썸네일에 대해 자동으로 기록합니다. 기존 월드에는 해당 월드에 실제로 사용한 AI 항목을 설정합니다. [VRChat AI 사용 표시 규정](https://creators.vrchat.com/worlds/ai-usage-disclosure/)

## 버전과 실행 범위

- Unity `2022.3.22f1`, Worlds SDK 및 Base SDK `3.10.7`, VPM CLI `0.1.28`, VRCLI `0.20.0`을 기준으로 합니다. SDK 버전이 다른 기존 프로젝트는 의존성을 검토한 뒤 연결합니다. [VRChat 권장 Unity 버전](https://creators.vrchat.com/sdk/upgrade/current-unity-version/) · [VRChat SDK 3.10.7](https://creators.vrchat.com/releases/release-3-10-7/)
- VRCLI 원본 릴리스는 PC와 Android를 지원합니다. 이 저장소의 패치는 iOS 대상과 플랫폼 확인, 업로드 없는 번들 빌드, 비공개 및 AI 태그 검사를 추가합니다. iOS 결과물은 VRChat용 에셋 번들이므로 별도 iOS 앱 서명이나 Xcode 프로젝트가 필요 없습니다. 호스팅 Windows 러너에서 세 플랫폼의 빌드 통과 여부는 Actions 실행 결과로 확인합니다. [VRCLI v0.20.0](https://github.com/kibalab/VRCLI/releases/tag/v0.20.0)
- Unity 설치 파일과 프로젝트 임포트 데이터를 캐시합니다. 공개 저장소에서는 기존 월드의 임포트 캐시와 번들 첨부를 비활성화합니다. Actions 로그와 커밋된 소스는 저장소의 공개 범위를 따릅니다.
