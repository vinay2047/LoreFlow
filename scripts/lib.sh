#!/usr/bin/env bash
# Shared configuration and helpers for the LoreFlow build/demo scripts.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# Optional local overrides. Keep this file out of git.
requested_model_provider="${LOREFLOW_MODEL_PROVIDER:-}"
if [[ -f "$ROOT/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$ROOT/.env"
  set +a
fi
export LOREFLOW_MODEL_PROVIDER="${requested_model_provider:-${LOREFLOW_MODEL_PROVIDER:-ollama}}"

: "${LOREFLOW_ENCODER_REVISION:=5c38ec7c405ec4b44b94cc5a9bb96e735b38267a}"
: "${LOREFLOW_OLLAMA_MODEL:=qwen3.5:9b-q4_K_M}"
: "${LOREFLOW_OLLAMA_DIGEST:=56671c2ab9385f9cfcb404638e32cd62d88e3501d44822208363c010179a3c90}"
: "${LOREFLOW_AVD:=Medium_Phone_API_37.0}"
: "${LOREFLOW_KOKORO_DIR:=$HOME/.cache/loreflow/kokoro}"
: "${LOREFLOW_PACKAGE_ROOT:=$ROOT/content/generated}"
: "${LOREFLOW_RECAP_ROOT:=$ROOT/content/recaps}"
: "${LOREFLOW_LOCAL_FILES_ONLY:=0}"

export LOREFLOW_ENCODER_REVISION
export LOREFLOW_OLLAMA_MODEL
export LOREFLOW_OLLAMA_DIGEST
export LOREFLOW_PACKAGE_ROOT
export LOREFLOW_RECAP_ROOT

VENV_DIR="$ROOT/.venv"
PYTHON="$VENV_DIR/bin/python"
APP_DIR="$ROOT/app"
KOKORO_PY="$LOREFLOW_KOKORO_DIR/.venv/bin/python"
KOKORO_MODEL="$LOREFLOW_KOKORO_DIR/kokoro-v1.0.int8.onnx"
KOKORO_VOICES="$LOREFLOW_KOKORO_DIR/voices-v1.0.bin"
WAKE_DIR="$APP_DIR/android/app/src/debug/assets/wake-model"
LOG_DIR="$ROOT/.loreflow/logs"
RUN_DIR="$ROOT/.loreflow/run"
LOCK_DIR="$ROOT/.loreflow/demo.lock"

OLLAMA_URL="http://127.0.0.1:11434"
OLLAMA_PID=""
KOKORO_PID=""
BACKEND_PID=""
FLUTTER_PID=""
EMULATOR_PID=""
EMULATOR_SERIAL=""
LOCK_HELD=0

mkdir -p "$LOG_DIR" "$RUN_DIR"

log() {
  printf '\n==> %s\n' "$*"
}

warn() {
  printf 'warning: %s\n' "$*" >&2
}

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Missing required command: $1"
}

need_file() {
  [[ -f "$1" ]] || die "Missing required file: $1"
}

need_exec() {
  [[ -x "$1" ]] || die "Missing required executable: $1"
}

require_venv() {
  if [[ ! -x "$PYTHON" ]]; then
    die "Python virtual environment is missing. Run ./scripts/setup.sh first."
  fi
}

write_pid() {
  local name=$1
  local pid=$2
  if [[ -n "$pid" ]]; then
    printf '%s\n' "$pid" >"$RUN_DIR/$name.pid"
  fi
}

read_pid() {
  local name=$1
  if [[ -f "$RUN_DIR/$name.pid" ]]; then
    cat "$RUN_DIR/$name.pid"
  fi
}

clear_pid() {
  rm -f "$RUN_DIR/$1.pid"
}

terminate_pid() {
  local label=$1
  local pid=$2
  local timeout=${3:-10}

  if [[ -z "$pid" ]] || ! kill -0 "$pid" 2>/dev/null; then
    return 0
  fi

  log "Stopping $label (pid $pid)"
  kill -TERM "$pid" 2>/dev/null || true

  local ticks=$((timeout * 10))
  local elapsed=0
  while kill -0 "$pid" 2>/dev/null; do
    if (( elapsed >= ticks )); then
      warn "$label did not exit after SIGTERM; sending SIGKILL"
      kill -KILL "$pid" 2>/dev/null || true
      break
    fi
    sleep 0.1
    elapsed=$((elapsed + 1))
  done
}

port_pid() {
  lsof -tiTCP:"$1" -sTCP:LISTEN 2>/dev/null | head -n 1
}

stop_loreflow_port() {
  local port=$1
  local label=$2
  local pattern=$3
  local pid
  local command

  pid="$(port_pid "$port" || true)"
  [[ -n "$pid" ]] || return 0

  command="$(ps -p "$pid" -o command= 2>/dev/null || true)"
  if [[ "$command" =~ $pattern ]]; then
    terminate_pid "$label" "$pid" 10
  else
    die "Port $port is in use by a non-LoreFlow process: $command"
  fi
}

port_open() {
  (exec 3<>"/dev/tcp/127.0.0.1/$1") >/dev/null 2>&1
}

acquire_demo_lock() {
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    printf '%s\n' "$$" >"$LOCK_DIR/pid"
    LOCK_HELD=1
    return 0
  fi

  local pid=""
  if [[ -f "$LOCK_DIR/pid" ]]; then
    pid="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"
  fi
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    die "A LoreFlow demo is already running (pid $pid). Stop it with Ctrl-C or run ./scripts/stop-demo.sh."
  fi

  warn "Removing stale demo lock"
  rm -rf "$LOCK_DIR"
  mkdir "$LOCK_DIR" || die "Could not create demo lock: $LOCK_DIR"
  printf '%s\n' "$$" >"$LOCK_DIR/pid"
  LOCK_HELD=1
}

release_demo_lock() {
  if [[ "$LOCK_HELD" == "1" ]]; then
    rm -rf "$LOCK_DIR"
    LOCK_HELD=0
  fi
}

wait_port() {
  local label=$1
  local port=$2
  local timeout=${3:-120}
  local elapsed=0

  until port_open "$port"; do
    if (( elapsed >= timeout )); then
      die "$label did not listen on 127.0.0.1:$port within ${timeout}s"
    fi
    sleep 1
    elapsed=$((elapsed + 1))
  done
}

ollama_up() {
  curl -fsS --max-time 3 "$OLLAMA_URL/api/tags" >/dev/null 2>&1
}

ollama_model_ok() {
  local tags
  tags="$(curl -fsS --max-time 5 "$OLLAMA_URL/api/tags" 2>/dev/null)" || return 1
  LOREFLOW_OLLAMA_TAGS="$tags" "$PYTHON" - "$LOREFLOW_OLLAMA_MODEL" "$LOREFLOW_OLLAMA_DIGEST" <<'PY'
import json
import os
import sys

try:
    tags = json.loads(os.environ["LOREFLOW_OLLAMA_TAGS"])
except Exception:
    raise SystemExit(1)
model, digest = sys.argv[1], sys.argv[2]
raise SystemExit(0 if any(
    item.get("name") == model and item.get("digest") == digest
    for item in tags.get("models", [])
) else 1)
PY
}

ollama_actual_digest() {
  local tags
  tags="$(curl -fsS --max-time 5 "$OLLAMA_URL/api/tags" 2>/dev/null)" || {
    printf 'server unavailable'
    return
  }
  LOREFLOW_OLLAMA_TAGS="$tags" "$PYTHON" - "$LOREFLOW_OLLAMA_MODEL" <<'PY'
import json
import os
import sys

try:
    tags = json.loads(os.environ["LOREFLOW_OLLAMA_TAGS"])
except Exception:
    print("server unavailable")
    raise SystemExit(0)
model = sys.argv[1]
for item in tags.get("models", []):
    if item.get("name") == model:
        print(item.get("digest", "unknown digest"))
        break
else:
    print("model not installed")
PY
}

ensure_venv() {
  need_cmd uv
  if [[ ! -x "$PYTHON" ]]; then
    log "Creating Python 3.14 virtual environment"
    uv venv --python 3.14 "$VENV_DIR"
  fi
  log "Installing Python service dependencies"
  uv pip install --python "$PYTHON" -r "$ROOT/service/requirements.txt"
}

prepare_media() {
  local recordings_sha="$ROOT/content/sources/recordings.sha256"
  local title url
  local needs_verify=0

  for title in carbuncle engineer; do
    if [[ ! -f "$ROOT/content/sources/$title.m4a" ]]; then
      needs_verify=1
    fi
  done

  if (( needs_verify == 0 )); then
    log "Audiobook media already prepared"
    return
  fi

  need_cmd ffmpeg
  need_cmd ffprobe
  need_cmd curl
  need_cmd shasum

  for title in carbuncle engineer; do
    if [[ ! -f "$ROOT/content/sources/$title.mp3" ]]; then
      case "$title" in
        carbuncle) url="https://archive.org/download/adventures_holmes/adventureholmes_07_doyle.mp3" ;;
        engineer) url="https://archive.org/download/adventures_holmes/adventureholmes_09_doyle.mp3" ;;
        *) die "Unknown recording: $title" ;;
      esac
      log "Downloading $title.mp3"
      curl -fL --retry 3 --retry-delay 2 "$url" \
        -o "$ROOT/content/sources/$title.mp3"
    fi
  done

  log "Verifying source recordings"
  (cd "$ROOT" && shasum -a 256 -c "$recordings_sha")

  for title in carbuncle engineer; do
    if [[ ! -f "$ROOT/content/sources/$title.m4a" ]]; then
      log "Encoding $title.m4a"
      ffmpeg -nostdin -v error -i "$ROOT/content/sources/$title.mp3" \
        -map_metadata -1 -ac 1 -c:a aac -b:a 64k -movflags +faststart \
        -fflags +bitexact -flags:a +bitexact \
        "$ROOT/content/sources/$title.m4a"
    fi
  done
}

build_content() {
  need_cmd ffmpeg
  need_cmd ffprobe
  need_file "$ROOT/content/sources/carbuncle.json"
  need_file "$ROOT/content/sources/engineer.json"

  local local_flag=""
  if [[ "$LOREFLOW_LOCAL_FILES_ONLY" == "1" ]]; then
    local_flag="--local-files-only"
  fi

  log "Building content packages"
  "$PYTHON" -m service.content build \
    --output "$LOREFLOW_PACKAGE_ROOT" \
    --encoder-revision "$LOREFLOW_ENCODER_REVISION" \
    $local_flag \
    "$ROOT/content/sources/carbuncle.json" \
    "$ROOT/content/sources/engineer.json"

  log "Exporting phone assets"
  "$PYTHON" -m service.content export-phone \
    "$LOREFLOW_PACKAGE_ROOT" "$APP_DIR/assets/library"
}

build_app() {
  need_cmd flutter
  log "Building Android debug APK"
  (
    cd "$APP_DIR"
    flutter pub get --enforce-lockfile
    flutter build apk --debug --no-pub
  )
}

setup_kokoro() {
  need_cmd uv
  need_cmd curl
  need_cmd shasum
  mkdir -p "$LOREFLOW_KOKORO_DIR"

  if [[ ! -x "$KOKORO_PY" ]]; then
    log "Creating Kokoro Python 3.12 environment"
    uv venv --python 3.12 "$LOREFLOW_KOKORO_DIR/.venv"
  fi

  log "Installing Kokoro dependencies"
  uv pip install --python "$KOKORO_PY" -r "$ROOT/service/requirements-kokoro.txt"

  if [[ ! -f "$KOKORO_MODEL" || ! -f "$KOKORO_VOICES" ]]; then
    log "Downloading Kokoro model files"
    curl -fL --retry 3 --retry-delay 2 \
      "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/kokoro-v1.0.int8.onnx" \
      -o "$KOKORO_MODEL"
    curl -fL --retry 3 --retry-delay 2 \
      "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/voices-v1.0.bin" \
      -o "$KOKORO_VOICES"
  fi

  log "Verifying Kokoro model files"
  (
    cd "$LOREFLOW_KOKORO_DIR"
    shasum -a 256 -c <<'SHA256'
6e742170d309016e5891a994e1ce1559c702a2ccd0075e67ef7157974f6406cb  kokoro-v1.0.int8.onnx
bca610b8308e8d99f32e6fe4197e7ec01679264efed0cac9140fe9c29f1fbf7d  voices-v1.0.bin
SHA256
  )
}

setup_wake_model() {
  local files=(
    "decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx"
    "encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx"
    "joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx"
    "tokens.txt"
  )
  local file
  local missing=0
  for file in "${files[@]}"; do
    [[ -f "$WAKE_DIR/$file" ]] || missing=1
  done
  if (( missing == 0 )); then
    log "Wake-word model already staged"
    return
  fi

  need_cmd curl
  need_cmd shasum
  need_cmd tar

  local model="sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01"
  local tmp
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/loreflow-wake.XXXXXX")"
  mkdir -p "$WAKE_DIR"

  log "Downloading wake-word model"
  curl -fL --retry 3 --retry-delay 2 \
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/kws-models/$model.tar.bz2" \
    -o "$tmp/$model.tar.bz2"

  log "Verifying and staging wake-word model"
  printf '%s  %s\n' \
    f170013b4716e41b62b9bfd809687c207cef798ef9bc6534d524e17af9b6561a \
    "$tmp/$model.tar.bz2" | shasum -a 256 -c -
  tar -xjf "$tmp/$model.tar.bz2" -C "$tmp"
  cp "$tmp/$model/"*.int8.onnx "$tmp/$model/tokens.txt" "$WAKE_DIR/"
  rm -rf "$tmp"
}

start_ollama() {
  if ollama_up; then
    clear_pid ollama
    return
  fi
  need_cmd ollama
  log "Starting Ollama"
  nohup ollama serve >"$LOG_DIR/ollama.log" 2>&1 &
  OLLAMA_PID=$!
  write_pid ollama "$OLLAMA_PID"
  wait_port "Ollama" 11434 45
}

pull_pinned_model() {
  start_ollama

  if ollama_model_ok; then
    log "Pinned Ollama model is installed: $LOREFLOW_OLLAMA_MODEL"
    return
  fi

  log "Pulling $LOREFLOW_OLLAMA_MODEL (this can take several minutes)"
  ollama pull "$LOREFLOW_OLLAMA_MODEL"

  if ! ollama_model_ok; then
    die "Ollama model digest mismatch: expected $LOREFLOW_OLLAMA_DIGEST, got $(ollama_actual_digest)"
  fi
}

start_kokoro() {
  if [[ ! -x "$KOKORO_PY" ]]; then
    die "Kokoro is not installed. Run ./scripts/setup.sh (or use --no-kokoro)."
  fi
  need_file "$KOKORO_MODEL"
  need_file "$KOKORO_VOICES"

  if port_open 8002; then
    clear_pid kokoro
    log "Using existing Kokoro worker on 127.0.0.1:8002"
    return
  fi

  log "Starting Kokoro speech worker"
  (
    cd "$ROOT"
    exec "$KOKORO_PY" -m service.kokoro_speech "$KOKORO_MODEL" "$KOKORO_VOICES"
  ) >"$LOG_DIR/kokoro.log" 2>&1 &
  KOKORO_PID=$!
  write_pid kokoro "$KOKORO_PID"
  wait_port "Kokoro" 8002 120 || {
    tail -n 40 "$LOG_DIR/kokoro.log" >&2 || true
    die "Kokoro failed to start"
  }
}

start_backend() {
  require_venv
  need_file "$LOREFLOW_PACKAGE_ROOT/catalog.json"

  if port_open 8000; then
    clear_pid backend
    log "Using existing FastAPI backend on 127.0.0.1:8000"
    return
  fi

  log "Starting FastAPI backend with $LOREFLOW_MODEL_PROVIDER"
  (
    cd "$ROOT"
    LOREFLOW_BACKEND_PORT=8000 exec "$PYTHON" -m service
  ) >"$LOG_DIR/backend.log" 2>&1 &
  BACKEND_PID=$!
  write_pid backend "$BACKEND_PID"
  wait_port "FastAPI backend" 8000 120 || {
    tail -n 60 "$LOG_DIR/backend.log" >&2 || true
    die "FastAPI backend failed to start"
  }
}

find_android_tools() {
  if command -v adb >/dev/null 2>&1; then
    ADB_BIN="$(command -v adb)"
  elif [[ -x "${ANDROID_HOME:-}/platform-tools/adb" ]]; then
    ADB_BIN="$ANDROID_HOME/platform-tools/adb"
  elif [[ -x "$HOME/Library/Android/sdk/platform-tools/adb" ]]; then
    ADB_BIN="$HOME/Library/Android/sdk/platform-tools/adb"
  else
    die "adb not found. Install Android platform-tools or set ANDROID_HOME."
  fi

  if command -v emulator >/dev/null 2>&1; then
    EMULATOR_BIN="$(command -v emulator)"
  elif [[ -x "${ANDROID_HOME:-}/emulator/emulator" ]]; then
    EMULATOR_BIN="$ANDROID_HOME/emulator/emulator"
  elif [[ -x "$HOME/Library/Android/sdk/emulator/emulator" ]]; then
    EMULATOR_BIN="$HOME/Library/Android/sdk/emulator/emulator"
  else
    die "Android emulator not found. Install it or set ANDROID_HOME."
  fi
}

running_emulator() {
  "$ADB_BIN" devices | awk '$2 == "device" && $1 ~ /^emulator-/ { print $1; exit }'
}

ensure_emulator() {
  find_android_tools
  "$ADB_BIN" start-server >/dev/null 2>&1 || true

  local serial
  serial="$(running_emulator)"
  if [[ -n "$serial" ]]; then
    EMULATOR_SERIAL="$serial"
    log "Using running emulator: $serial"
  else
    if ! "$EMULATOR_BIN" -list-avds | grep -Fxq "$LOREFLOW_AVD"; then
      die "AVD '$LOREFLOW_AVD' not found. Create it in Android Studio or run LOREFLOW_AVD=<name> make demo."
    fi

    log "Launching AVD $LOREFLOW_AVD"
    nohup "$EMULATOR_BIN" \
      -avd "$LOREFLOW_AVD" \
      -no-boot-anim \
      -no-snapshot-load \
      -no-snapshot-save \
      >"$LOG_DIR/emulator.log" 2>&1 &
    EMULATOR_PID=$!
    write_pid emulator "$EMULATOR_PID"
    printf '%s\n' "$LOREFLOW_AVD" >"$RUN_DIR/emulator.avd"

    local elapsed=0
    until [[ -n "$serial" ]]; do
      if (( elapsed >= 180 )); then
        tail -n 40 "$LOG_DIR/emulator.log" >&2 || true
        die "Emulator did not appear within 180s"
      fi
      sleep 2
      elapsed=$((elapsed + 2))
      serial="$(running_emulator)"
    done
    EMULATOR_SERIAL="$serial"
  fi

  log "Waiting for Android to finish booting: $EMULATOR_SERIAL"
  "$ADB_BIN" -s "$EMULATOR_SERIAL" wait-for-device
  local elapsed=0
  until [[ "$("$ADB_BIN" -s "$EMULATOR_SERIAL" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" == "1" ]]; do
    if (( elapsed >= 300 )); then
      die "Emulator did not finish booting within 300s"
    fi
    sleep 2
    elapsed=$((elapsed + 2))
  done
  "$ADB_BIN" -s "$EMULATOR_SERIAL" shell input keyevent 82 >/dev/null 2>&1 || true
  printf '%s\n' "$EMULATOR_SERIAL" >"$RUN_DIR/emulator.serial"
  ensure_emulator_network
}

emulator_has_ip() {
  "$ADB_BIN" -s "$EMULATOR_SERIAL" shell \
    "ip -4 addr show wlan0 2>/dev/null | grep -q 'inet ' || ip -4 addr show eth0 2>/dev/null | grep -q 'inet '" \
    >/dev/null 2>&1
}

emulator_reaches_backend() {
  "$ADB_BIN" -s "$EMULATOR_SERIAL" shell \
    'printf "GET / HTTP/1.0\r\nHost: 10.0.2.2\r\n\r\n" | toybox nc -w 3 10.0.2.2 8000' \
    2>/dev/null | grep -q 'HTTP/'
}

ensure_emulator_network() {
  if [[ "$("$ADB_BIN" -s "$EMULATOR_SERIAL" shell settings get global airplane_mode_on 2>/dev/null | tr -d '\r')" == "1" ]]; then
    warn "Emulator is in airplane mode; enabling Wi-Fi for 10.0.2.2 networking"
  fi

  # AVDs keep these settings in userdata across boots. Without Wi-Fi/data the
  # guest has no route to the host, so help and speech fail with SocketException.
  "$ADB_BIN" -s "$EMULATOR_SERIAL" shell cmd connectivity airplane-mode disable >/dev/null 2>&1 || true
  "$ADB_BIN" -s "$EMULATOR_SERIAL" shell svc wifi enable >/dev/null 2>&1 || true
  "$ADB_BIN" -s "$EMULATOR_SERIAL" shell svc data enable >/dev/null 2>&1 || true

  local elapsed=0
  until emulator_has_ip; do
    if (( elapsed >= 60 )); then
      die "Emulator has no network address. Enable Wi-Fi in the emulator, then rerun ./scripts/demo.sh"
    fi
    sleep 2
    elapsed=$((elapsed + 2))
  done

  elapsed=0
  until emulator_reaches_backend; do
    if (( elapsed >= 30 )); then
      die "Emulator cannot reach FastAPI at 10.0.2.2:8000. Check macOS firewall settings or enable Wi-Fi in the emulator."
    fi
    sleep 2
    elapsed=$((elapsed + 2))
  done
  log "Emulator network reaches the host on 10.0.2.2"
}

stop_started_services() {
  terminate_pid "FastAPI backend" "$BACKEND_PID" 10
  clear_pid backend
  terminate_pid "Kokoro" "$KOKORO_PID" 10
  clear_pid kokoro
  terminate_pid "Ollama" "$OLLAMA_PID" 10
  clear_pid ollama
  BACKEND_PID=""
  KOKORO_PID=""
  OLLAMA_PID=""
}

stop_demo_emulator() {
  if [[ "${LOREFLOW_KEEP_EMULATOR:-0}" == "1" ]]; then
    warn "Leaving emulator running because LOREFLOW_KEEP_EMULATOR=1"
    clear_pid emulator
    rm -f "$RUN_DIR/emulator.serial" "$RUN_DIR/emulator.avd"
    EMULATOR_PID=""
    EMULATOR_SERIAL=""
    return 0
  fi

  local serial="${EMULATOR_SERIAL:-}"
  local adb_bin="${ADB_BIN:-adb}"
  if [[ -n "$serial" ]] && command -v "$adb_bin" >/dev/null 2>&1; then
    log "Closing emulator $serial"
    "$adb_bin" -s "$serial" emu kill >/dev/null 2>&1 || true
    local elapsed=0
    while "$adb_bin" devices 2>/dev/null | awk '{print $1}' | grep -Fxq "$serial"; do
      if (( elapsed >= 100 )); then
        warn "Emulator $serial is still shutting down"
        break
      fi
      sleep 0.2
      elapsed=$((elapsed + 1))
    done
  fi

  local pid="${EMULATOR_PID:-}"
  terminate_pid "emulator process" "$pid" 5
  clear_pid emulator
  rm -f "$RUN_DIR/emulator.serial" "$RUN_DIR/emulator.avd"
  EMULATOR_PID=""
  EMULATOR_SERIAL=""
}

reclaim_loreflow_ports() {
  stop_loreflow_port 8000 "FastAPI backend" '[Pp]ython[^ ]* -m service( |$)'
  clear_pid backend
  stop_loreflow_port 8002 "Kokoro" 'service\.kokoro_speech'
  clear_pid kokoro
}
