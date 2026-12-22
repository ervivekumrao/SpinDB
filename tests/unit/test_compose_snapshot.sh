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

test_nested_compose_features_parse() {
  local tmp_stack
  tmp_stack="$(mktemp)"
  cat > "${tmp_stack}" <<'EOF'
network: test-net
services:
  cache:
    engine: redis
    port: 6380
    depends_on:
      - postgres
    environment:
      REDIS_PASSWORD: test-password
    init_dir: ./init
EOF
  local tsv
  tsv="$(_parse_spindb_stack_tsv "${tmp_stack}")"
  assert_contains "${tsv}" "cache|redis|latest|6380" "Nested compose service fields missing"
  assert_contains "${tsv}" "postgres" "Nested depends_on missing"
  assert_contains "${tsv}" "REDIS_PASSWORD=test-password" "Nested environment missing"
  assert_contains "${tsv}" "./init" "Nested init_dir missing"
  rm -f "${tmp_stack}"
}

test_json_stack_parser() {
  local tmp_stack
  tmp_stack="$(mktemp --suffix=.json)"
  cat > "${tmp_stack}" <<'EOF'
{"network":"json-net","services":{"pg":{"engine":"postgres","port":5439,"depends_on":["cache"]},"cache":{"engine":"redis","port":6381}}}
EOF
  local tsv
  tsv="$(_parse_spindb_stack_tsv "${tmp_stack}")"
  assert_contains "${tsv}" "json-net" "JSON stack network missing"
  assert_contains "${tsv}" "pg|postgres|latest|5439" "JSON postgres service missing"
  assert_contains "${tsv}" "cache|redis|latest|6381" "JSON redis service missing"
  rm -f "${tmp_stack}"
}

test_compose_json_special_delimiters_and_order() {
  local tmp_stack
  tmp_stack="$(mktemp --suffix=.yaml)"
  cat > "${tmp_stack}" <<'EOF'
network: special-net
services:
  appdb:
    engine: mssql
    depends_on:
      - cache
    environment:
      JDBC_URL: "jdbc:sqlserver://host;databaseName=app"
      PIPE_VAL: "a|b|c"
  cache:
    engine: redis
EOF
  local raw_json ordered_json
  raw_json="$(_parse_spindb_stack_json "${tmp_stack}")"
  ordered_json="$(_resolve_stack_order_json "${raw_json}")"
  assert_contains "${ordered_json}" "jdbc:sqlserver://host;databaseName=app" "JSON parser corrupted semicolon in env value"
  assert_contains "${ordered_json}" "a|b|c" "JSON parser corrupted pipe in env value"

  local first_svc
  first_svc="$(printf '%s' "${ordered_json}" | python3 -c 'import json,sys; print(json.load(sys.stdin)["services"][0]["name"])')"
  assert_equals "cache" "${first_svc}" "Expected dependency 'cache' to be ordered before 'appdb'"
  rm -f "${tmp_stack}"
}

test_compose_validate_rejects_circular_deps() {
  local tmp_stack
  tmp_stack="$(mktemp --suffix=.yaml)"
  cat > "${tmp_stack}" <<'EOF'
services:
  a:
    engine: postgres
    depends_on:
      - b
  b:
    engine: redis
    depends_on:
      - a
EOF
  if compose_validate "${tmp_stack}" >/dev/null 2>&1; then
    rm -f "${tmp_stack}"
    printf "Expected circular depends_on to fail validation\n" >&2
    return 1
  fi
  rm -f "${tmp_stack}"
  return 0
}

run_test "Parse examples/spindb.yaml stack definition into TSV" test_sample_spindb_yaml_parses
run_test "Resolve explicit spindb.yaml compose file" test_find_compose_file_explicit
run_test "Snapshot directory resolution and name sanitization" test_snapshot_dir_and_name_sanitization
run_test "Snapshot listing handles empty snapshot directory cleanly" test_snapshot_list_on_empty_dir
run_test "Parse nested compose dependencies, environment, and init directory" test_nested_compose_features_parse
run_test "Parse JSON stack manifests" test_json_stack_parser
run_test "Preserve semicolons and pipes in JSON compose env values and resolve order" test_compose_json_special_delimiters_and_order
run_test "Reject circular depends_on in compose_validate" test_compose_validate_rejects_circular_deps

test_suite_end
