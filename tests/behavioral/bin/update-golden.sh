#!/usr/bin/env bash
set -euo pipefail
bin=$(cd "$(dirname "$0")" && pwd)
export BEHAVIORAL_REPORT_DIR=${BEHAVIORAL_REPORT_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/sauron-golden.XXXXXX")}
BEHAVIORAL_MODE=golden_master BEHAVIORAL_UPDATE_GOLDEN=1 "$bin/run-tests.sh"
printf 'Review the complete proposed set: git diff --no-index %q %q\n' "$bin/../expected" "$BEHAVIORAL_REPORT_DIR/proposed"
