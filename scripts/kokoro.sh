#!/usr/bin/env bash
# Run only the Kokoro speech worker in the foreground.

set -euo pipefail

# shellcheck source=scripts/lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

need_exec "$KOKORO_PY"
need_file "$KOKORO_MODEL"
need_file "$KOKORO_VOICES"

log "Kokoro listening on http://127.0.0.1:8002"
exec "$KOKORO_PY" -m service.kokoro_speech "$KOKORO_MODEL" "$KOKORO_VOICES"
