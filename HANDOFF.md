# HANDOFF

## 최종 작업 도구
- Antigravity - Gemini 4 Neon

## 마지막 작업 일시 및 커밋
- 2026-12-26 / 별도 인스펙터 창(Detached Window + SSE 실시간 연동) 구현

## 완료된 작업
- **별도 인스펙터 창 UI 및 브릿지 서버 실시간 연동**
  - `tools/inspector_window.html` 신규 추가: 외부 의존성 없는 독립 웹 인스펙터(`http://127.0.0.1:3030/ui`) — SSE 실시간 동기화, 줄 번호 거터, `Tab` 들여쓰기, `⌘S` 저장, 상위 위젯 브레드크럼, 1단계 Undo, AI 수정(`codex exec`), Auto/Manual Reload 토글, 수동 `반영 (r)` / `재시작 (R)` 지원
  - `tools/visual_inspector_server.mjs`: `GET /`, `GET /ui`, `GET /state`, `GET /events`(SSE), `POST /open-ui`(macOS Chrome/Brave/Edge `--app` 팝업 창 또는 기본 브라우저 실행), `--open-ui` CLI 옵션 추가
- **Flutter 오버레이 분리(Detach) 모드 연동 (`lib/dev_tools/visual_code_inspector.dart`)**
  - 우측 하단 플로팅 바 및 편집기 패널 헤더에 `[새 창]` 분리 버튼 추가
  - 분리 모드(`_detachedMode`)에서는 앱 내 편집기 패널을 숨긴 채 Inspect 클릭 시 별도 창으로 즉시 전송(`widget_name`, `ancestors` 포함) + 미니 전송 토스트 표시, `[내장]` 버튼으로 언제든 앱 내장 패널 복귀 가능
- **이전 커밋(`f026515`) 포함 사항**
  - macOS Xcode 27 `MACOSX_DEPLOYMENT_TARGET = 12.0` 상향
  - `_MacOSDeleteBounceGuard`, `_InspectorOverlayHost`, 연속 Inspect 모드 유지, 편집기 좌측 경계 드래그 폭 조절

## 진행 중 / 미해결 이슈
- `mobile-alumni-connect` 프로젝트에 Git `dev_dependencies`로 연결 완료(로컬 미커밋 상태).
- `tools/run_dev.sh`는 데모 앱 기준이며, 외부 프로젝트는 `node tools/visual_inspector_server.mjs --project-root="..." --with-flutter --auto-reload --open-ui`로 실행 가능.

## 다음 에이전트가 바로 할 일 (Next Step)
1. `mobile-alumni-connect`에서 `--open-ui` 또는 앱 내 `[새 창]` 버튼으로 별도 인스펙터 창 실동작 검증.
2. 필요 시 `README.md`에 별도 창(`--open-ui`, `/ui`, `/events`, `/open-ui`) 사용법 반영 및 `tools/run_dev.sh`에 `--project-root`/`--open-ui` 지원 추가.
