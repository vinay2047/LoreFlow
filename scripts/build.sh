#!/usr/bin/env bash
# Build the LoreFlow content packages, phone assets, and Android debug APK.

set -euo pipefail

# shellcheck source=scripts/lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

usage() {
  cat <<'EOF'
Usage: ./scripts/build.sh [options]

Options:
  --skip-content  Reuse content/generated and app/assets/library.
  --skip-apk      Do not build the Flutter Android debug APK.
  --offline       Use only the cached BGE encoder for search vectors.
  -h, --help      Show this help.
EOF
}

SKIP_CONTENT=0
SKIP_APK=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-content) SKIP_CONTENT=1 ;;
    --skip-apk) SKIP_APK=1 ;;
    --offline) LOREFLOW_LOCAL_FILES_ONLY=1 ;;
    -h|--help) usage; exit 0 ;;
    *) die "Unknown option: $1 (try --help)" ;;
  esac
  shift
done

require_venv

if (( SKIP_CONTENT == 0 )); then
  prepare_media
  build_content
else
  log "Skipping content build"
fi

if (( SKIP_APK == 0 )); then
  build_app
else
  log "Skipping APK build"
fi

log "Build complete"
