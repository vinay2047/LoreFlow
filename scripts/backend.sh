#!/usr/bin/env bash
# Run only the FastAPI help service in the foreground.

set -euo pipefail

# shellcheck source=scripts/lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

require_venv
need_file "$LOREFLOW_PACKAGE_ROOT/catalog.json"

log "FastAPI listening on http://127.0.0.1:${LOREFLOW_BACKEND_PORT:-8000}"
exec "$PYTHON" -m service
