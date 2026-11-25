#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
COMPOSE_FILE="$REPO_ROOT/tests/behavioral/docker/compose.yml"

PROJECT_NAME="${BEHAVIORAL_PROJECT:-sauron-behav-$$}"
MODE="${BEHAVIORAL_MODE:-all}"
SCENARIOS="${BEHAVIORAL_SCENARIOS:-}"
REPORT_DIR="${BEHAVIORAL_REPORT_DIR:-$REPO_ROOT/tests/behavioral-reports}"
UPDATE_GOLDEN="${BEHAVIORAL_UPDATE_GOLDEN:-0}"
GIT_REV="${BEHAVIORAL_GIT_REV:-$(git -C "$REPO_ROOT" rev-parse --short HEAD 2>/dev/null || echo working-tree)}"
BUILD_FLAGS="${BEHAVIORAL_BUILD_FLAGS:-}"

mkdir -p "$REPORT_DIR"

export BEHAVIORAL_MODE="$MODE"
export BEHAVIORAL_SCENARIOS="$SCENARIOS"
export BEHAVIORAL_REPORT_HOST_DIR="$REPORT_DIR"
export BEHAVIORAL_UPDATE_GOLDEN="$UPDATE_GOLDEN"
export BEHAVIORAL_STRICT_KNOWN="${BEHAVIORAL_STRICT_KNOWN:-0}"
export BEHAVIORAL_GIT_REV="$GIT_REV"

cleanup() {
  local rc=$?
  echo "[behavioral] Collecting service logs into $REPORT_DIR..."
  docker compose -p "$PROJECT_NAME" -f "$COMPOSE_FILE" logs --no-color legacy-cgi > "$REPORT_DIR/legacy-cgi.log" 2>&1 || true
  docker compose -p "$PROJECT_NAME" -f "$COMPOSE_FILE" logs --no-color rest-api   > "$REPORT_DIR/rest-api.log"   2>&1 || true
  docker compose -p "$PROJECT_NAME" -f "$COMPOSE_FILE" logs --no-color postgres   > "$REPORT_DIR/postgres.log"   2>&1 || true
  echo "[behavioral] Tearing down Docker Compose project '$PROJECT_NAME'..."
  docker compose -p "$PROJECT_NAME" -f "$COMPOSE_FILE" down -v --remove-orphans >/dev/null 2>&1 || true
  exit "$rc"
}
trap cleanup EXIT

echo "[behavioral] Building test image (project=$PROJECT_NAME, mode=$MODE, rev=$GIT_REV)..."
# shellcheck disable=SC2086
docker compose -p "$PROJECT_NAME" -f "$COMPOSE_FILE" build $BUILD_FLAGS

echo "[behavioral] Starting postgres, legacy-cgi, and rest-api..."
docker compose -p "$PROJECT_NAME" -f "$COMPOSE_FILE" up -d --wait postgres legacy-cgi rest-api

echo "[behavioral] Executing Perl behavioral test suite..."
docker compose -p "$PROJECT_NAME" -f "$COMPOSE_FILE" run --rm runner \
  prove -lv /srv/sauron/tests/behavioral/t/behavioral.t
