# HANDOFF

## 최종 작업 도구
- Antigravity - Gemini 4 Neon

## 마지막 작업 일시 및 커밋
- 2026-12-26 / macOS 실기기 검증 및 에디터 UX 개선 반영

## 완료된 작업
- **macOS Xcode 27 빌드 호환성 수정**
  - `macos/Runner.xcodeproj/project.pbxproj`의 `Debug`/`Profile`/`Release` `MACOSX_DEPLOYMENT_TARGET`를 `10.15` → `12.0`으로 상향
- **macOS `TextField` 삭제 되튀김 수정 및 `Overlay` 보강 (`lib/dev_tools/visual_code_inspector.dart`)**
  - `_MacOSDeleteBounceGuard` (`TextInputFormatter` + 전용 `FocusNode` 키 이벤트 추적)로 macOS `NSTextInputClient`/IME 삭제 직후 이전 텍스트가 되튀기는 현상 차단
  - 코드 에디터의 `autocorrect`, `enableSuggestions`, `smartDashesType`, `smartQuotesType`, `spellCheckConfiguration` 비활성화 및 프로그래밍 텍스트 로드 시 `composing: TextRange.empty` 초기화
  - `_InspectorOverlayHost`로 패널 전용 `Overlay`를 제공해 `MaterialApp.builder` 환경에서도 우클릭 메뉴·선택 오버레이가 안전하게 동작하도록 수정
- **Inspect 모드 연속 탐색 및 편집기 폭 조절 (`lib/dev_tools/visual_code_inspector.dart`)**
  - 화면 위젯 클릭 시 Inspect 모드를 유지해 연속 탐색 가능 (편집기 창 내부 요소 클릭 또는 `[Inspect]` 버튼으로 해제, 요청 시퀀스 가드 `_extractRequestSeq` 포함)
  - 편집기 좌측 경계 드래그 리사이즈 핸들 추가 (최소 `320px` ~ 최대 `1280px`, 더블클릭 시 기본 `470px` 복원)

## 진행 중 / 미해결 이슈
- 외부 FlutterFlow 프로젝트(`mobile-alumni-connect`)에 Git `dev_dependencies`로 연결해 실동작 검증 진행 중.
- `tools/run_dev.sh`는 현재 데모 앱 기준이며, 외부 프로젝트 실행은 `node tools/visual_inspector_server.mjs --project-root="..." --with-flutter ...`로 지원함 (필요 시 `run_dev.sh`에도 `--project-root` 래핑 추가 가능).

## 다음 에이전트가 바로 할 일 (Next Step)
1. `mobile-alumni-connect` 등 외부 프로젝트에서 `VisualCodeInspector` 추출·편집·Undo·AI 수정 동작 검증.
2. 필요 시 `tools/run_dev.sh`에 `--project-root` 옵션 지원 추가.
