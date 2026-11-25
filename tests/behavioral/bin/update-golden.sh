#!/usr/bin/env bash
set -euo pipefail

# Explicitly regenerate checked-in golden master snapshots.
# Never invoked automatically during normal test runs.
# Review all changes with `git diff tests/behavioral/expected/` before committing.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"

echo "[behavioral] Explicitly updating golden master snapshots..."
BEHAVIORAL_MODE=golden_master \
BEHAVIORAL_UPDATE_GOLDEN=1 \
  "$SCRIPT_DIR/run-tests.sh"

echo ""
echo "[behavioral] Golden snapshots updated under tests/behavioral/expected/."
echo "[behavioral] Review changes before committing:"
git -C "$REPO_ROOT" status -s tests/behavioral/expected/ || true
