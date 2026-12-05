#!/usr/bin/env bash
# One-time LoreFlow setup: Python, content, Ollama, Kokoro, wake model, APK.

set -euo pipefail

# shellcheck source=scripts/lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

usage() {
  cat <<'EOF'
Usage: ./scripts/setup.sh [options]

Options:
  --offline       Build search vectors from the cached BGE encoder only.
  --skip-ollama   Do not pull or verify the pinned Ollama model.
  --skip-kokoro   Do not install the Kokoro speech worker.
  --skip-wake     Do not stage the "Hey Bramble" wake-word model.
  --skip-content  Reuse existing content/generated packages.
  --skip-apk      Do not build the Android debug APK.
  -h, --help      Show this help.
EOF
}

SKIP_OLLAMA=0
SKIP_KOKORO=0
SKIP_WAKE=0
SKIP_CONTENT=0
SKIP_APK=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --offline) LOREFLOW_LOCAL_FILES_ONLY=1 ;;
    --skip-ollama) SKIP_OLLAMA=1 ;;
    --skip-kokoro) SKIP_KOKORO=1 ;;
    --skip-wake) SKIP_WAKE=1 ;;
    --skip-content) SKIP_CONTENT=1 ;;
    --skip-apk) SKIP_APK=1 ;;
    -h|--help) usage; exit 0 ;;
    *) die "Unknown option: $1 (try --help)" ;;
  esac
  shift
done

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  stop_started_services
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

log "Checking host tools"
need_cmd uv
need_cmd curl
need_cmd shasum
need_cmd ffmpeg
need_cmd ffprobe
need_cmd flutter

ensure_venv
prepare_media

if (( SKIP_KOKORO == 0 )); then
  setup_kokoro
fi

if (( SKIP_WAKE == 0 )); then
  setup_wake_model
fi

if (( SKIP_OLLAMA == 0 )); then
  pull_pinned_model
fi

build_args=()
(( SKIP_CONTENT == 1 )) && build_args+=(--skip-content)
(( SKIP_APK == 1 )) && build_args+=(--skip-apk)
[[ "$LOREFLOW_LOCAL_FILES_ONLY" == "1" ]] && build_args+=(--offline)

if (( ${#build_args[@]} > 0 )); then
  "$ROOT/scripts/build.sh" "${build_args[@]}"
else
  "$ROOT/scripts/build.sh"
fi

log "Setup complete"
printf 'Start the full demo with:\n\n  ./scripts/demo.sh\n\n'
