# MotionStudio 작업 지침

- iPadOS 17 이상과 ARM64 iPad Pro 12.9 M1을 대상으로 합니다. `project.yml`을 수정하고 XcodeGen으로 프로젝트를 생성합니다.
- 앱 기능은 SwiftUI와 Apple 로컬 프레임워크로 구현합니다. 유료 Apple Developer 계정, 외부 처리 서비스, 유료 SDK, 광고, 결제를 추가하지 않습니다.
- 입력 원본 파일은 읽기 전용으로 다룹니다. 분석 프록시와 미리보기 해상도는 최종 렌더링에서 분리합니다.
- 타임라인과 데이터 출력에서 원본의 유리수 PTS를 유지합니다. 프레임 주소를 명목 FPS로 추정하거나 지원하지 않는 출력을 암묵적으로 다운스케일하지 않습니다.
- 기능 변경 시 macOS에서 `swift test`와 XcodeGen 기반 unsigned ARM64 장치 빌드를 실행합니다. iPad 앱 호스트 검증은 Xcode 또는 수동 CI의 시뮬레이터 옵션으로 실행합니다. CI 워크플로와 패키징 스크립트는 `.github/workflows/ipados.yml`과 `scripts/package-ipa.sh`에 있습니다.
- 실제 기기, SideStore 설치, 고해상도 코덱 검증 결과는 시뮬레이터나 컴파일 결과와 구분합니다. 미검증 입력을 지원 완료로 표시하지 않습니다.
