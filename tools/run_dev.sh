#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
SERVER_SCRIPT="${SCRIPT_DIR}/visual_inspector_server.mjs"
FLUTTER_PID_FILE="${FLUTTER_PID_FILE:-/tmp/flutter_inspector.pid}"
SERVER_PID_FILE="/tmp/flutter_inspector_server.pid"
SERVER_LOG_FILE="/tmp/flutter_inspector_server.log"
INSPECTOR_PORT="${INSPECTOR_PORT:-3030}"

AUTO_RELOAD=false
FLUTTER_EXTRA_ARGS=()

for arg in "$@"; do
  case "$arg" in
    --auto-reload)
      AUTO_RELOAD=true
      ;;
    -h|--help)
      cat <<'EOF'
Usage:
  ./tools/run_dev.sh                     # 브릿지 서버만 백그라운드 실행 (수동 Hot Reload)
  ./tools/run_dev.sh --auto-reload       # 브릿지 서버(--auto-reload) + flutter run 동시 실행
  ./tools/run_dev.sh --auto-reload -d macos  # 추가 flutter run 인자 전달 가능
EOF
      exit 0
      ;;
    *)
      FLUTTER_EXTRA_ARGS+=("$arg")
      ;;
  esac
done

if ! command -v node >/dev/null 2>&1; then
  echo "[Error] node 명령어를 찾을 수 없습니다. Node.js를 먼저 설치해 주세요." >&2
  exit 1
fi

cd "${PROJECT_ROOT}"

# FlutterFlow 프로젝트(.ff-project 또는 .flutterflowignore 존재) 자동 보호
if [[ -f "${PROJECT_ROOT}/.ff-project" || -f "${PROJECT_ROOT}/.flutterflowignore" ]]; then
  FF_IGNORE="${PROJECT_ROOT}/.flutterflowignore"
  touch "${FF_IGNORE}"
  for entry in "tools/" "lib/dev_tools/"; do
    if ! grep -qxF "${entry}" "${FF_IGNORE}"; then
      echo "${entry}" >> "${FF_IGNORE}"
      echo "[Inspector] .flutterflowignore에 '${entry}' 보호 경로를 추가했습니다."
    fi
  done
fi

# 이미 떠 있는 기존 인스펙터 서버가 있으면 정리할지 확인/안내
if lsof -iTCP:"${INSPECTOR_PORT}" -sTCP:LISTEN -t >/dev/null 2>&1; then
  EXISTING_PID="$(lsof -iTCP:"${INSPECTOR_PORT}" -sTCP:LISTEN -t | head -n 1)"
  echo "[Info] 포트 ${INSPECTOR_PORT}에서 기존 프로세스(PID ${EXISTING_PID})가 실행 중입니다. 재시작합니다..."
  kill "${EXISTING_PID}" 2>/dev/null || true
  sleep 0.4
fi

if [[ "${AUTO_RELOAD}" == "true" ]]; then
  if ! command -v flutter >/dev/null 2>&1; then
    echo "[Error] flutter 명령어를 찾을 수 없습니다. Flutter SDK PATH를 확인해 주세요." >&2
    exit 1
  fi

  SERVER_PID=""
  cleanup() {
    echo ""
    echo "[Inspector] 종료 정리 중..."
    if [[ -n "${SERVER_PID}" ]] && kill -0 "${SERVER_PID}" 2>/dev/null; then
      kill "${SERVER_PID}" 2>/dev/null || true
      wait "${SERVER_PID}" 2>/dev/null || true
      echo "[Inspector] 백그라운드 Node 브릿지 서버(PID ${SERVER_PID}) 종료 완료"
    fi
    rm -f "${FLUTTER_PID_FILE}" "${SERVER_PID_FILE}"
  }
  trap cleanup EXIT INT TERM

  echo "[Inspector] Node.js 브릿지 서버를 --auto-reload 모드로 시작합니다..."
  node "${SERVER_SCRIPT}" --auto-reload --port="${INSPECTOR_PORT}" --pid-file="${FLUTTER_PID_FILE}" \
    > "${SERVER_LOG_FILE}" 2>&1 &
  SERVER_PID=$!
  echo "${SERVER_PID}" > "${SERVER_PID_FILE}"

  # 서버 준비 대기 (최대 3초)
  for _ in {1..15}; do
    if ! kill -0 "${SERVER_PID}" 2>/dev/null; then
      echo "[Error] 브릿지 서버가 비정상 종료되었습니다. 로그를 확인하세요: ${SERVER_LOG_FILE}" >&2
      cat "${SERVER_LOG_FILE}" >&2
      exit 1
    fi
    if curl -sf "http://127.0.0.1:${INSPECTOR_PORT}/health" >/dev/null 2>&1; then
      break
    fi
    sleep 0.2
  done

  echo "[Inspector] 브릿지 서버 실행 중 (PID: ${SERVER_PID}, URL: http://127.0.0.1:${INSPECTOR_PORT})"
  echo "[Inspector] 로그 파일: ${SERVER_LOG_FILE}"
  echo "[Inspector] Flutter 앱을 실행합니다 (PID 파일: ${FLUTTER_PID_FILE})..."

  # -d / --device-id 옵션이 지정되지 않았으면 macOS 기본 디바이스 지정
  HAS_DEVICE_FLAG=false
  for farg in "${FLUTTER_EXTRA_ARGS[@]+"${FLUTTER_EXTRA_ARGS[@]}"}"; do
    if [[ "$farg" == "-d" || "$farg" == --device-id* ]]; then
      HAS_DEVICE_FLAG=true
      break
    fi
  done

  if [[ "${HAS_DEVICE_FLAG}" == "true" ]]; then
    flutter run --pid-file="${FLUTTER_PID_FILE}" "${FLUTTER_EXTRA_ARGS[@]}"
  else
    flutter run -d macos --pid-file="${FLUTTER_PID_FILE}" "${FLUTTER_EXTRA_ARGS[@]+"${FLUTTER_EXTRA_ARGS[@]}"}"
  fi
else
  # 일반 모드: 브릿지 서버만 백그라운드로 실행 후 안내 출력
  nohup node "${SERVER_SCRIPT}" --port="${INSPECTOR_PORT}" --pid-file="${FLUTTER_PID_FILE}" \
    > "${SERVER_LOG_FILE}" 2>&1 &
  SERVER_PID=$!
  echo "${SERVER_PID}" > "${SERVER_PID_FILE}"
  sleep 0.4

  if ! kill -0 "${SERVER_PID}" 2>/dev/null; then
    echo "[Error] 브릿지 서버 실행에 실패했습니다. 로그를 확인하세요: ${SERVER_LOG_FILE}" >&2
    cat "${SERVER_LOG_FILE}" >&2
    exit 1
  fi

  cat <<EOF
==============================================================
  Visual Code Inspector 브릿지 서버가 백그라운드로 실행되었습니다.
  - 서버 주소 : http://127.0.0.1:${INSPECTOR_PORT}
  - 서버 PID  : ${SERVER_PID} (${SERVER_PID_FILE})
  - 로그 파일 : ${SERVER_LOG_FILE}
  - AutoReload: OFF (수동 Hot Reload 모드)

  [다음 단계]
  1) 별도 터미널에서 Flutter 앱을 실행하세요:
     flutter run -d macos
  2) 앱 우측 하단의 [Inspect] 버튼을 눌러 위젯을 클릭·편집한 뒤
     Flutter 터미널에서 'r'을 눌러 Hot Reload로 반영하세요.
  3) 자동 Hot Reload까지 한 번에 쓰려면:
     ./tools/run_dev.sh --auto-reload
  4) 백그라운드 서버 종료:
     kill \$(cat ${SERVER_PID_FILE})
==============================================================
EOF
fi
