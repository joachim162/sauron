#!/usr/bin/env bash
set -euo pipefail

# Cross-revision behavioral comparison (Use Case B).
# Builds and executes an isolated Docker Compose stack for a reference Git
# revision and for the current candidate revision, captures canonical
# behavioral bundles for each, and compares them with the shared Perl
# comparator & reporter.
#
# Usage:
#   tests/behavioral/bin/compare-revisions.sh <reference-git-ref> [candidate-git-ref]
#
# If candidate-git-ref is omitted, the current working tree is used.

if [ "$#" -lt 1 ]; then
  echo "Usage: $0 <reference-git-ref> [candidate-git-ref]" >&2
  exit 2
fi

REF_SPEC="$1"
CAND_SPEC="${2:-WORKING_TREE}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
REPORT_DIR="${BEHAVIORAL_REPORT_DIR:-$REPO_ROOT/tests/behavioral-reports/cross-revision}"
mkdir -p "$REPORT_DIR"

REF_SHA="$(git -C "$REPO_ROOT" rev-parse --verify --end-of-options "${REF_SPEC}^{commit}")"
if [ "$CAND_SPEC" = "WORKING_TREE" ]; then
  CAND_SHA="working-tree($(git -C "$REPO_ROOT" rev-parse HEAD))"
else
  CAND_SHA="$(git -C "$REPO_ROOT" rev-parse --verify --end-of-options "${CAND_SPEC}^{commit}")"
fi

TMP_BASE="$(mktemp -d "${TMPDIR:-/tmp}/sauron-behav-xrev.XXXXXX")"
REF_DIR="$TMP_BASE/ref"
CAND_DIR="$TMP_BASE/cand"
REF_PROJECT="sauron-behav-ref-$$"
CAND_PROJECT="sauron-behav-cand-$$"

cleanup() {
  local rc=$?
  for pair in "$REF_PROJECT:$REF_DIR" "$CAND_PROJECT:$CAND_DIR"; do
    local tree=${pair#*:} project=${pair%%:*}
    if [[ -f $tree/tests/behavioral/docker/compose.yml && ! -s $REPORT_DIR/$project.log ]]; then
      docker compose -p "$project" -f "$tree/tests/behavioral/docker/compose.yml" logs --no-color > "$REPORT_DIR/$project.log" 2>&1 || true
    fi
  done
  docker compose -p "$REF_PROJECT"  -f "$REF_DIR/tests/behavioral/docker/compose.yml"  down -v --remove-orphans >/dev/null 2>&1 || true
  docker compose -p "$CAND_PROJECT" -f "$CAND_DIR/tests/behavioral/docker/compose.yml" down -v --remove-orphans >/dev/null 2>&1 || true
  docker rmi -f "sauron-behavioral:ref-$$" "sauron-behavioral:cand-$$" >/dev/null 2>&1 || true
  rm -rf "$TMP_BASE"
  exit "$rc"
}
trap cleanup EXIT

prepare_tree() {
  local spec="$1"
  local dest="$2"
  mkdir -p "$dest"
  if [ "$spec" = "WORKING_TREE" ]; then
    git -C "$REPO_ROOT" ls-files -z | tar -C "$REPO_ROOT" --null -T - -cf - | tar -C "$dest" -xf -
  else
    git -C "$REPO_ROOT" archive "$spec" | tar -C "$dest" -xf -
  fi
  rm -rf "$dest/tests/behavioral"
  mkdir -p "$dest/tests/behavioral"
  tar -C "$REPO_ROOT/tests/behavioral" -cf - . | tar -C "$dest/tests/behavioral" -xf -
}

run_capture() {
  local project="$1"
  local tree="$2"
  local rev_label="$3"
  local bundle_name="$4"
  local image_tag="$5"

  local compose_file="$tree/tests/behavioral/docker/compose.yml"
  echo "[cross-rev] Building $rev_label (project=$project)..."
  BEHAVIORAL_IMAGE="$image_tag" \
  BEHAVIORAL_REPORT_HOST_DIR="$REPORT_DIR" \
    docker compose -p "$project" -f "$compose_file" build

  echo "[cross-rev] Starting stack for $rev_label..."
  BEHAVIORAL_IMAGE="$image_tag" \
  BEHAVIORAL_REPORT_HOST_DIR="$REPORT_DIR" \
    docker compose -p "$project" -f "$compose_file" up -d --wait postgres legacy-cgi rest-api

  echo "[cross-rev] Capturing behavioral bundle for $rev_label..."
  BEHAVIORAL_IMAGE="$image_tag" \
  BEHAVIORAL_REPORT_HOST_DIR="$REPORT_DIR" \
  BEHAVIORAL_GIT_REV="$rev_label" \
  BEHAVIORAL_SCENARIOS="${BEHAVIORAL_SCENARIOS:-}" \
    docker compose -p "$project" -f "$compose_file" run --rm runner \
      perl /srv/sauron/tests/behavioral/bin/capture-bundle.pl \
        --output "/reports/${bundle_name}" \
        --rev "$rev_label"

  docker compose -p "$project" -f "$compose_file" logs --no-color > "$REPORT_DIR/$project.log"
  docker compose -p "$project" -f "$compose_file" down -v --remove-orphans >/dev/null 2>&1 || true
}

prepare_tree "$REF_SHA" "$REF_DIR"
if [[ $CAND_SPEC == WORKING_TREE ]]; then prepare_tree WORKING_TREE "$CAND_DIR"; else prepare_tree "$CAND_SHA" "$CAND_DIR"; fi

run_capture "$REF_PROJECT"  "$REF_DIR"  "$REF_SHA"  "reference-bundle.json" "sauron-behavioral:ref-$$"
run_capture "$CAND_PROJECT" "$CAND_DIR" "$CAND_SHA" "candidate-bundle.json" "sauron-behavioral:cand-$$"

echo "[cross-rev] Comparing reference ($REF_SHA) vs candidate ($CAND_SHA)..."
docker run --rm \
  -e BEHAVIORAL_SCENARIOS="${BEHAVIORAL_SCENARIOS:-}" \
  -v "$REPORT_DIR:/reports" \
  --entrypoint perl \
  "sauron-behavioral:cand-$$" \
  /srv/sauron/tests/behavioral/bin/compare-bundles.pl \
    --reference /reports/reference-bundle.json \
    --candidate /reports/candidate-bundle.json \
    --report-dir /reports
