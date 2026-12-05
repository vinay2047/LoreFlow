#!/usr/bin/env bash
# Start the LoreFlow models, FastAPI backend, emulator, and Flutter app.

set -euo pipefail

# shellcheck source=scripts/lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

usage() {
  cat <<'EOF'
Usage: ./scripts/demo.sh [options] [-- <flutter run args>]

Options:
  --build          Rebuild content and the APK before starting.
  --avd NAME       Override the Android Virtual Device name.
  --no-kokoro      Skip the Kokoro speech worker.
  --keep-emulator  Leave the emulator running on exit.
  -h, --help       Show this help.

The script starts:
  1. Ollama (when using local Qwen)
  2. Kokoro speech on 127.0.0.1:8002
  3. FastAPI on 127.0.0.1:8000
  4. An Android emulator, if none is running
  5. flutter run against that emulator

On exit it stops the services it started, closes the emulator, and removes locks.
EOF
}

DO_BUILD=0
USE_KOKORO=1
FLUTTER_ARGS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --build) DO_BUILD=1 ;;
    --avd) shift; [[ $# -gt 0 ]] || die "--avd needs a name"; LOREFLOW_AVD=$1 ;;
    --no-kokoro) USE_KOKORO=0 ;;
    --keep-emulator) LOREFLOW_KEEP_EMULATOR=1 ;;
    -h|--help) usage; exit 0 ;;
    --) shift; FLUTTER_ARGS=("$@"); break ;;
    *) die "Unknown option: $1 (try --help)" ;;
  esac
  shift
done

cleanup() {
  local status=$?
  trap - EXIT
  # Finish cleanup even if the terminal sends another Ctrl-C.
  trap '' INT TERM
  terminate_pid "Flutter" "$FLUTTER_PID" 10
  clear_pid flutter
  FLUTTER_PID=""
  stop_started_services
  stop_demo_emulator
  release_demo_lock
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

acquire_demo_lock

if (( DO_BUILD == 1 )); then
  "$ROOT/scripts/build.sh"
fi

require_venv
need_file "$LOREFLOW_PACKAGE_ROOT/catalog.json" || die "Content packages are missing. Run ./scripts/setup.sh first."
need_cmd curl
need_cmd flutter

case "$LOREFLOW_MODEL_PROVIDER" in
  gemini) [[ -n "${GEMINI_API_KEY:-}" ]] || die "Set GEMINI_API_KEY in your shell or .env." ;;
  ollama) ;;
  *) die "LOREFLOW_MODEL_PROVIDER must be ollama or gemini" ;;
esac

reclaim_loreflow_ports
if [[ "$LOREFLOW_MODEL_PROVIDER" == "ollama" ]]; then
  start_ollama
  if ! ollama_model_ok; then
    die "Pinned Ollama model is unavailable. Expected $LOREFLOW_OLLAMA_MODEL at $LOREFLOW_OLLAMA_DIGEST, got $(ollama_actual_digest). Run ./scripts/setup.sh."
  fi
  log "Ollama model ready: $LOREFLOW_OLLAMA_MODEL"
fi

if (( USE_KOKORO == 1 )); then
  start_kokoro
fi

start_backend
ensure_emulator

log "Launching LoreFlow on $EMULATOR_SERIAL"
printf 'Service log: %s\n' "$LOG_DIR/backend.log"
printf 'Kokoro log:  %s\n' "$LOG_DIR/kokoro.log"
printf 'Emulator log: %s\n\n' "$LOG_DIR/emulator.log"

if (( ${#FLUTTER_ARGS[@]} > 0 )); then
  (cd "$APP_DIR" && exec flutter run -d "$EMULATOR_SERIAL" "${FLUTTER_ARGS[@]}") &
else
  (cd "$APP_DIR" && exec flutter run -d "$EMULATOR_SERIAL") &
fi
FLUTTER_PID=$!
write_pid flutter "$FLUTTER_PID"
wait "$FLUTTER_PID"
