#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
# ==============================================================================
# tests/unit/test_cli.sh - Unit Tests for CLI Routing & Argument Parsing
# ==============================================================================

set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TESTS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
PROJECT_ROOT="$(cd "${TESTS_DIR}/.." && pwd)"

source "${TESTS_DIR}/test_harness.sh"

test_suite_start "CLI Interface & Argument Routing"

test_help_flags() {
  "${PROJECT_ROOT}/bin/spinctl" --help >/dev/null
  "${PROJECT_ROOT}/bin/spinctl" -h >/dev/null
  return 0
}

test_invalid_option_fails() {
  if "${PROJECT_ROOT}/bin/spinctl" --invalid-flag-xyz >/dev/null 2>&1; then
    printf "Expected invalid option to exit with non-zero\n" >&2
    return 1
  fi
  return 0
}

test_help_lists_all_18_engines() {
  local help_out
  help_out="$("${PROJECT_ROOT}/bin/spinctl" --help)"

  local expected_engines=(
    "mysql" "mariadb" "postgres" "pgvector" "postgis" "timescaledb"
    "mssql" "oracle" "mongodb" "db2" "redis" "valkey" "libsql" "clickhouse" "cockroach"
    "snowflake" "duckdb" "databricks"
  )

  for eng in "${expected_engines[@]}"; do
    assert_contains "${help_out}" "${eng}" "Help output missing engine: ${eng}"
  done
}

test_enterprise_flags_advertised() {
  local help_out
  help_out="$("${PROJECT_ROOT}/bin/spinctl" --help)"
  assert_contains "${help_out}" "--bind" "Missing --bind"
  assert_contains "${help_out}" "--bind-all" "Missing --bind-all"
  assert_contains "${help_out}" "--memory" "Missing --memory"
  assert_contains "${help_out}" "--cpus" "Missing --cpus"
  assert_contains "${help_out}" "--force" "Missing --force"
  assert_contains "${help_out}" "--rebuild" "Missing --rebuild"
  assert_contains "${help_out}" "--versions" "Missing --versions"
  assert_contains "${help_out}" "--ttl" "Missing --ttl"
  assert_contains "${help_out}" "--seed" "Missing --seed"
  assert_contains "${help_out}" "--init-dir" "Missing --init-dir"
  assert_contains "${help_out}" "--network" "Missing --network"
  assert_contains "${help_out}" "--password-file" "Missing --password-file"
  assert_contains "${help_out}" "--tls" "Missing --tls"
  assert_contains "${help_out}" "--healthcheck-cmd" "Missing --healthcheck-cmd"
  assert_contains "${help_out}" "branch" "Missing branch subcommand"
  assert_contains "${help_out}" "migrate" "Missing migrate subcommand"
  assert_contains "${help_out}" "mcp" "Missing mcp subcommand"
}

test_missing_flag_values_fail() {
  if "${PROJECT_ROOT}/bin/spinctl" -t >/dev/null 2>&1; then
    printf "Expected missing -t value to fail\n" >&2
    return 1
  fi
  if "${PROJECT_ROOT}/bin/spinctl" --ttl >/dev/null 2>&1; then
    printf "Expected missing --ttl value to fail\n" >&2
    return 1
  fi
  return 0
}

test_leading_engine_flag_with_subcommand() {
  local out
  out="$("${PROJECT_ROOT}/bin/spinctl" -e docker versions postgres)"
  assert_contains "${out}" "postgres" "Leading -e docker should route to versions subcommand"
}

run_test "Help flags exit 0" test_help_flags
run_test "Invalid flags exit non-zero" test_invalid_option_fails
run_test "Missing valued flag arguments exit non-zero" test_missing_flag_values_fail
run_test "Leading -e flag routes cleanly to subcommands" test_leading_engine_flag_with_subcommand
run_test "Help output advertises all 18 supported engines" test_help_lists_all_18_engines
run_test "Help output advertises enterprise security, TTL, seed & resource flags" test_enterprise_flags_advertised

test_suite_end
