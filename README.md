# Flutter Visual Code Inspector

Flutter 앱 화면 위에서 위젯을 클릭해 **원본 Dart 코드 추출 · 직접 편집 · 저장 · 1단계 Undo · Hot Reload**를 수행할 수 있는 개발 전용 오버레이 툴입니다.

- **외부 Dart/npm 패키지 의존성 0개**
- **Release / Profile 빌드 안전**: `kDebugMode`에서만 활성화되며, 배포 빌드에서는 원본 `child`를 그대로 반환합니다.
- **크로스플랫폼 지원**: macOS / Windows / Web(Chrome) 지원 (`dart:io` `HttpClient` + Web `fetch` 자동 분기)

---

## 1. 다른 Flutter 프로젝트에 연결하기 (패키지 방식)

파일을 복사하지 않고 `dev_dependencies`로 연결합니다.

### (A) Git 저장소로 연결 (권장)
대상 프로젝트의 `pubspec.yaml`에 추가합니다.

```yaml
dev_dependencies:
  flutter_code_inspector:
    git:
      url: https://github.com/sjuri20/flutter-code-inspector.git
      ref: main
```

### (B) 로컬 경로로 연결 (같은 PC에서 바로 수정하며 쓸 때)
```yaml
dev_dependencies:
  flutter_code_inspector:
    path: ../flutter-code-inspector
```

패키지 설치:
```bash
flutter pub get
```

---

## 2. `lib/main.dart`에 래핑하기

대상 프로젝트의 `MaterialApp.builder`에 `VisualCodeInspector`를 감쌉니다.

```dart
import 'package:flutter/material.dart';
import 'package:flutter_code_inspector/flutter_code_inspector.dart';

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      // ...
      builder: (context, child) {
        return VisualCodeInspector(
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: ...,
    );
  }
}
```

> 포트를 변경하려면 `VisualCodeInspector(serverUrl: 'http://127.0.0.1:3031', child: ...)` 처럼 지정하세요.

---

## 3. 브릿지 서버 + 앱 실행하기

브릿지 서버는 **이 저장소(`flutter-code-inspector`) 한 곳에서만** 실행하고, `--project-root` (또는 `-ProjectRoot`)로 **대상 프로젝트 경로**를 지정하면 됩니다.

### Windows (PowerShell)
```powershell
cd "<flutter-code-inspector 경로>"

# 대상 프로젝트를 Chrome으로 실행 (수동 모드 기본, UI에서 자동/수동 토글 가능)
.\tools\run_dev.ps1 -ProjectRoot "C:\path\to\your_flutter_app"

# 자동 Hot Reload ON으로 시작
.\tools\run_dev.ps1 -ProjectRoot "C:\path\to\your_flutter_app" -AutoReload

# 포트 / 디바이스 변경 예시
.\tools\run_dev.ps1 -ProjectRoot "C:\path\to\your_flutter_app" -Device chrome -WebPort 5555 -Port 3030
```

브릿지 서버만 단독 실행하려면:
```powershell
node tools\visual_inspector_server.mjs --project-root="C:\path\to\your_flutter_app" --port=3030
```

### macOS (bash)
```bash
cd "<flutter-code-inspector 경로>"

# 브릿지 서버만 실행 (대상 프로젝트 지정)
node tools/visual_inspector_server.mjs --project-root="/path/to/your_flutter_app" --auto-reload

# 이 저장소의 데모 앱 실행
./tools/run_dev.sh --auto-reload
```

---

## 4. 인스펙터 사용법

1. 앱 우측 하단의 **`[Inspect]`** 버튼을 클릭합니다.
2. 화면의 위젯을 클릭하면 소스 파일 경로와 해당 위젯 코드가 패널에 추출됩니다.
3. 코드를 수정하고 **`저장 및 반영`**을 클릭합니다.
4. 상단 헤더 컨트롤:
   - **`Manual Reload` / `Auto Reload` 배지 클릭**: 저장 시 자동 Hot Reload ON/OFF를 런타임에 전환합니다.
   - **`반영 (r)` 버튼 클릭**: 수동 모드에서도 즉시 Hot Reload(`r`) 신호를 전송합니다.
   - *(참고: 브릿지 서버를 `--with-flutter`로 실행하거나 macOS `run_dev.sh`로 PID 파일을 연결한 경우 동작합니다.)*
5. 직전 수정 내용을 되돌리려면 **`실행 취소 (Undo)`** 버튼을 클릭합니다 (1단계 백업 복원).

---

## 5. 브릿지 서버 옵션 & API

### CLI 옵션 / 환경 변수
| 옵션 | 환경 변수 | 기본값 | 설명 |
|---|---|---|---|
| `--project-root=<path>` | `INSPECTOR_PROJECT_ROOT` | 저장소 루트 | 대상 Flutter 프로젝트 경로 |
| `--port=<number>` | `INSPECTOR_PORT` / `PORT` | `3030` | HTTP 브릿지 서버 포트 |
| `--auto-reload` | `AUTO_RELOAD` | `false` | 저장/AI 수정/Undo 후 자동 Hot Reload |
| `--with-flutter` | - | `false` | 브릿지가 `flutter run`을 자식 프로세스로 관리 (`stdin` 기반 Hot Reload) |
| `--device=<name>` | - | `macos` (mac) / `chrome` (win) | `--with-flutter` 사용 시 대상 디바이스 |
| `--web-port=<port>` | - | - | 웹 디바이스 실행 시 포트 |
| `--pid-file=<path>` | `FLUTTER_PID_FILE` | `/tmp/...` (POSIX) / `%TEMP%` (Win) | macOS/Linux `SIGUSR1`/`SIGUSR2` 대상 PID 파일 |
| - | `INSPECTOR_BACKUP_FILE` | `/tmp/...` (POSIX) / `%TEMP%` (Win) | 1단계 Undo 백업 JSON 경로 |
| - | `CODEX_BIN` | `codex` | AI 위젯 수정 시 사용할 CLI |

### HTTP 엔드포인트
- `GET /health` — 서버 상태, `auto_reload`, `can_reload`, `managed_flutter`, `can_undo` 조회
- `POST /extract` — 위젯 소스 코드 스니펫 추출
- `POST /save` — 수정 코드 저장 (1단계 백업 생성)
- `POST /undo` — 직전 저장 이전 원본 복원
- `POST /ai-edit` — Codex CLI 기반 자연어 위젯 수정
- `POST /settings` — `{ "auto_reload": true | false }` 런타임 토글
- `POST /reload` — `{ "mode": "reload" | "restart" }` 수동 Hot Reload / Hot Restart

---

## 6. 주의 사항
- AI 위젯 수정(`POST /ai-edit`)은 로컬 PC `PATH`에 `codex` CLI가 설치되어 있어야 동작합니다.
- 이 저장소 자체를 데모 앱으로 실행할 때는 `.\tools\run_dev.ps1` (Windows) 또는 `./tools/run_dev.sh --auto-reload` (macOS)를 사용하세요.
- **업데이트 방법**: 이 저장소에서 수정·푸시한 뒤, 대상 프로젝트에서 `flutter pub upgrade flutter_code_inspector`를 실행하면 반영됩니다.
