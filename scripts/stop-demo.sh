#!/usr/bin/env bash
# Stop everything started by ./scripts/demo.sh and close the emulator.

set -euo pipefail

# shellcheck source=scripts/lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

usage() {
  cat <<'EOF'
Usage: ./scripts/stop-demo.sh [options]

Stops a running demo, then cleans up any services, emulator, and lock left
behind by an interrupted run.

Options:
  --keep-emulator  Leave the emulator running.
  -h, --help       Show this help.
EOF
}

KEEP_EMULATOR=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --keep-emulator) KEEP_EMULATOR=1 ;;
    -h|--help) usage; exit 0 ;;
    *) die "Unknown option: $1 (try --help)" ;;
  esac
  shift
done
LOREFLOW_KEEP_EMULATOR=$KEEP_EMULATOR

stop_recorded_service() {
  local name=$1
  local label=$2
  local pattern=$3
  local timeout=${4:-10}
  local pid
  local command

  pid="$(read_pid "$name" || true)"
  [[ -n "$pid" ]] || return 0
  if ! kill -0 "$pid" 2>/dev/null; then
    clear_pid "$name"
    return 0
  fi

  command="$(ps -p "$pid" -o command= 2>/dev/null || true)"
  if [[ "$command" =~ $pattern ]]; then
    terminate_pid "$label" "$pid" "$timeout"
  else
    warn "Not stopping $label pid $pid; unexpected command: $command"
  fi
  clear_pid "$name"
}

log "Stopping LoreFlow demo"

initial_lock_pid=""
if [[ -f "$LOCK_DIR/pid" ]]; then
  initial_lock_pid="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"
fi

# Let flutter run exit first so demo.sh leaves its wait and runs its own cleanup.
stop_recorded_service flutter "Flutter" 'flutter_tools\.snapshot run'

demo_pid=""
if [[ -f "$LOCK_DIR/pid" ]]; then
  demo_pid="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"
fi
if [[ -n "$demo_pid" ]] && kill -0 "$demo_pid" 2>/dev/null; then
  demo_command="$(ps -p "$demo_pid" -o command= 2>/dev/null || true)"
  if [[ "$demo_command" =~ scripts/demo\.sh ]]; then
    terminate_pid "LoreFlow demo" "$demo_pid" 30
  else
    warn "Not stopping demo pid $demo_pid; unexpected command: $demo_command"
  fi
fi

stop_recorded_service backend "FastAPI backend" '[Pp]ython[^ ]* -m service( |$)'
stop_recorded_service kokoro "Kokoro" 'service\.kokoro_speech'
stop_recorded_service ollama "Ollama (started by demo)" 'ollama serve'

# An interrupted run may leave listeners without a matching PID file.
( reclaim_loreflow_ports ) || warn "Could not reclaim every LoreFlow port"

if [[ -f "$RUN_DIR/emulator.serial" ]]; then
  EMULATOR_SERIAL="$(cat "$RUN_DIR/emulator.serial" 2>/dev/null || true)"
fi
if [[ -f "$RUN_DIR/emulator.pid" ]]; then
  emulator_pid="$(cat "$RUN_DIR/emulator.pid" 2>/dev/null || true)"
  if [[ -n "$emulator_pid" ]] && kill -0 "$emulator_pid" 2>/dev/null; then
    emulator_command="$(ps -p "$emulator_pid" -o command= 2>/dev/null || true)"
    if [[ "$emulator_command" =~ (emulator|qemu-system) ]]; then
      EMULATOR_PID=$emulator_pid
    else
      warn "Not stopping emulator pid $emulator_pid; unexpected command: $emulator_command"
    fi
  fi
fi

if command -v adb >/dev/null 2>&1; then
  ADB_BIN="$(command -v adb)"
elif [[ -x "${ANDROID_HOME:-}/platform-tools/adb" ]]; then
  ADB_BIN="$ANDROID_HOME/platform-tools/adb"
elif [[ -x "$HOME/Library/Android/sdk/platform-tools/adb" ]]; then
  ADB_BIN="$HOME/Library/Android/sdk/platform-tools/adb"
fi

stop_demo_emulator

current_lock_pid=""
if [[ -f "$LOCK_DIR/pid" ]]; then
  current_lock_pid="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"
fi
if [[ -n "$current_lock_pid" && "$current_lock_pid" != "$initial_lock_pid" ]] \
    && kill -0 "$current_lock_pid" 2>/dev/null; then
  warn "A new LoreFlow demo started (pid $current_lock_pid); leaving its state alone"
else
  rm -f "$RUN_DIR"/*.pid
  rm -rf "$LOCK_DIR"
fi
log "LoreFlow demo stopped"
