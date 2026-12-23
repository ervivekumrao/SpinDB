#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.

set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TESTS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
PROJECT_ROOT="$(cd "${TESTS_DIR}/.." && pwd)"

source "${TESTS_DIR}/test_harness.sh"
source "${PROJECT_ROOT}/lib/catalog.sh"
source "${PROJECT_ROOT}/lib/port.sh"

test_suite_start "Engine Catalog Subsystem"

test_catalog_has_all_supported_engines() {
  local expected=(mysql mariadb postgres pgvector postgis timescaledb mssql oracle mongodb db2 redis valkey libsql clickhouse cockroach snowflake duckdb databricks)
  local count
  count="$(list_catalog_engines | wc -l)"
  assert_equals "18" "${count}" "Catalog should contain exactly 18 engines"
  for engine in "${expected[@]}"; do
    assert_contains "$(list_catalog_engines)" "${engine}" "Catalog missing ${engine}"
  done
}

test_catalog_aliases_and_fields() {
  assert_equals "postgres" "$(normalize_catalog_engine postgresql)" "PostgreSQL alias mismatch"
  assert_equals "5432" "$(get_catalog_engine_field postgres defaultPort)" "Postgres catalog port mismatch"
  assert_equals "/var/lib/postgresql/data" "$(get_catalog_engine_field postgres dataPath)" "Postgres data path mismatch"
  assert_equals "9000" "$(get_catalog_engine_field clickhouse secondaryPort)" "ClickHouse secondary port mismatch"
  assert_equals "rdb" "$(get_catalog_engine_field redis snapshotFormat)" "Redis snapshot format mismatch"
}

test_catalog_backed_port_helpers() {
  assert_equals "5432" "$(get_default_port_for_engine postgresql)" "Catalog-backed normalization mismatch"
  assert_equals "8080" "$(get_secondary_port_for_engine cockroach)" "Catalog-backed secondary port mismatch"
  assert_equals "postgres" "$(normalize_engine_name postgresql)" "Catalog-backed engine normalization mismatch"
}

run_test "Catalog contains all supported engines" test_catalog_has_all_supported_engines
run_test "Catalog aliases and fields resolve correctly" test_catalog_aliases_and_fields
run_test "Existing port helpers use catalog fields" test_catalog_backed_port_helpers

test_suite_end
