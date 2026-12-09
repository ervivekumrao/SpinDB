#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
# ==============================================================================
# tests/unit/test_compose_snapshot.sh - Unit Tests for Compose & Snapshots
# ==============================================================================

set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TESTS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
PROJECT_ROOT="$(cd "${TESTS_DIR}/.." && pwd)"

source "${TESTS_DIR}/test_harness.sh"
source "${PROJECT_ROOT}/lib/logger.sh"
source "${PROJECT_ROOT}/lib/compose.sh"
source "${PROJECT_ROOT}/lib/snapshot.sh"

test_suite_start "Compose Orchestration & Snapshot Helpers"

test_sample_spindb_yaml_parses() {
  local tsv
  tsv="$(_parse_spindb_stack_tsv "${PROJECT_ROOT}/examples/spindb.yaml")"
  assert_contains "${tsv}" "spindb-demo-net" "Parsed TSV missing network name"
  assert_contains "${tsv}" "app-postgres" "Parsed TSV missing app-postgres"
  assert_contains "${tsv}" "app-cache" "Parsed TSV missing app-cache"
  assert_contains "${tsv}" "redis" "Parsed TSV missing redis engine"
}

test_find_compose_file_explicit() {
  local found
  found="$(find_compose_file "${PROJECT_ROOT}/examples/spindb.yaml")"
  assert_equals "${PROJECT_ROOT}/examples/spindb.yaml" "${found}" "Explicit compose path mismatch"

  if find_compose_file "/tmp/does-not-exist-spindb.yaml" >/dev/null 2>&1; then
    printf "Expected missing compose file to return non-zero\n" >&2
    return 1
  fi
  return 0
}

test_snapshot_dir_and_name_sanitization() {
  local tmp_snap
  tmp_snap="$(mktemp -d)"
  SPINDB_SNAPSHOT_DIR="${tmp_snap}"
  assert_equals "${tmp_snap}" "$(get_snapshot_dir)" "Custom SPINDB_SNAPSHOT_DIR mismatch"
  assert_equals "my_snap_01.bak" "$(_sanitize_snapshot_name "my/snap:01.bak")" "Snapshot name sanitization failed"
  rm -rf "${tmp_snap}"
}

test_snapshot_list_on_empty_dir() {
  local tmp_snap
  tmp_snap="$(mktemp -d)"
  SPINDB_SNAPSHOT_DIR="${tmp_snap}"
  local list_out
  list_out="$(snapshot_list)"
  assert_contains "${list_out}" "No snapshots found" "Empty snapshot dir message mismatch"
  rm -rf "${tmp_snap}"
}

run_test "Parse examples/spindb.yaml stack definition into TSV" test_sample_spindb_yaml_parses
run_test "Resolve explicit spindb.yaml compose file" test_find_compose_file_explicit
run_test "Snapshot directory resolution and name sanitization" test_snapshot_dir_and_name_sanitization
run_test "Snapshot listing handles empty snapshot directory cleanly" test_snapshot_list_on_empty_dir

test_suite_end
