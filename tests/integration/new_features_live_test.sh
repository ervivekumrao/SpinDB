#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
# ==============================================================================
# tests/integration/new_features_live_test.sh - Live Tests for Compose, Snapshot, TTL & JSON CLI
# ==============================================================================

set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TESTS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
PROJECT_ROOT="$(cd "${TESTS_DIR}/.." && pwd)"

source "${TESTS_DIR}/test_harness.sh"

test_suite_start "Live Integration: Compose Stack, Snapshots, TTL Prune & JSON Output"

resolve_test_engine() {
  if [[ -n "${SPINDB_TEST_ENGINE:-}" ]]; then
    if command -v "${SPINDB_TEST_ENGINE}" >/dev/null 2>&1 && "${SPINDB_TEST_ENGINE}" info >/dev/null 2>&1; then
      echo "${SPINDB_TEST_ENGINE}"
      return 0
    fi
    return 1
  fi
  if command -v podman >/dev/null 2>&1 && podman info >/dev/null 2>&1; then
    echo "podman"
  elif command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    echo "docker"
  fi
}
ACTIVE_ENGINE="$(resolve_test_engine || true)"

TMP_DIR="$(mktemp -d)"
export SPINDB_SNAPSHOT_DIR="${TMP_DIR}/snapshots"
STACK_FILE="${TMP_DIR}/spindb.yaml"
STACK_NET="spindb-test-net-$$"
STACK_REDIS="spindb-stack-redis-$$"
TTL_REDIS="spindb-ttl-redis-$$"
SNAP_NAME="test-snap-$$"
RESTORE_REDIS="spindb-restored-redis-$$"

cleanup() {
  if [[ -n "${ACTIVE_ENGINE}" ]]; then
    "${PROJECT_ROOT}/bin/spinctl" down -f "${STACK_FILE}" >/dev/null 2>&1 || true
    "${ACTIVE_ENGINE}" rm -f "${STACK_REDIS}" "${TTL_REDIS}" "${RESTORE_REDIS}" >/dev/null 2>&1 || true
    "${ACTIVE_ENGINE}" network rm "${STACK_NET}" >/dev/null 2>&1 || true
  fi
  rm -rf "${TMP_DIR}" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

cat > "${STACK_FILE}" <<EOF
network: ${STACK_NET}
services:
  ${STACK_REDIS}:
    engine: redis
    version: "7-alpine"
    port: 16379
    ttl: 1h
EOF

test_compose_up_status_down() {
  [[ -n "${ACTIVE_ENGINE}" ]] || return 1

  "${PROJECT_ROOT}/bin/spinctl" up -f "${STACK_FILE}" >/dev/null

  local status_json
  status_json="$("${PROJECT_ROOT}/bin/spinctl" status --json)"
  assert_contains "${status_json}" "${STACK_REDIS}" "status --json missing compose redis container"
  echo "${status_json}" | python3 -m json.tool >/dev/null

  local env_json
  env_json="$("${PROJECT_ROOT}/bin/spinctl" env "${STACK_REDIS}" --format json)"
  python3 -c 'import json, sys; p = json.loads(sys.argv[1]).get("port"); assert p == "16379", f"expected port 16379, got {p!r}"' "${env_json}"
  assert_contains "${env_json}" '"port":"16379"' "env --format json port mismatch"

  local compose_status
  compose_status="$("${PROJECT_ROOT}/bin/spinctl" compose status -f "${STACK_FILE}")"
  assert_contains "${compose_status}" "${STACK_REDIS}" "compose status missing service"
}

test_snapshot_create_list_restore_rm() {
  "${PROJECT_ROOT}/bin/spinctl" snapshot create "${STACK_REDIS}" "${SNAP_NAME}" >/dev/null 2>&1

  local list_out
  list_out="$("${PROJECT_ROOT}/bin/spinctl" snapshot list)"
  assert_contains "${list_out}" "${SNAP_NAME}" "snapshot list missing created snapshot"

  "${PROJECT_ROOT}/bin/spinctl" -t redis -v 7-alpine -p 16380 -n "${RESTORE_REDIS}" >/dev/null 2>&1
  "${PROJECT_ROOT}/bin/spinctl" snapshot restore "${RESTORE_REDIS}" "${SNAP_NAME}" >/dev/null 2>&1
  local running
  running="$("${ACTIVE_ENGINE}" inspect -f '{{.State.Running}}' "${RESTORE_REDIS}" 2>/dev/null | tr -d '[:space:]' || echo "false")"
  assert_equals "true" "${running}" "Restored container is not running"

  "${PROJECT_ROOT}/bin/spinctl" snapshot rm "${SNAP_NAME}" >/dev/null 2>&1
}

test_ttl_label_and_prune_expired() {
  # Spin a container with a 1s TTL, wait 2s, and prune --expired
  "${PROJECT_ROOT}/bin/spinctl" -t redis -v 7-alpine -p 16381 -n "${TTL_REDIS}" --ttl 1s >/dev/null 2>&1
  sleep 2
  "${PROJECT_ROOT}/bin/spinctl" prune --expired >/dev/null 2>&1

  if "${ACTIVE_ENGINE}" inspect "${TTL_REDIS}" >/dev/null 2>&1; then
    printf "Expected expired container %s to be pruned\n" "${TTL_REDIS}" >&2
    return 1
  fi
  return 0
}

test_compose_down_teardown() {
  "${PROJECT_ROOT}/bin/spinctl" down -f "${STACK_FILE}" >/dev/null 2>&1
  if "${ACTIVE_ENGINE}" inspect "${STACK_REDIS}" >/dev/null 2>&1; then
    printf "Expected stack container %s to be removed by down\n" "${STACK_REDIS}" >&2
    return 1
  fi
  return 0
}

run_test "Multi-DB compose up, status --json, env --format json" test_compose_up_status_down
run_test "Container snapshot create, list, restore, and remove" test_snapshot_create_list_restore_rm
run_test "TTL expiration label & spinctl prune --expired" test_ttl_label_and_prune_expired
run_test "Multi-DB compose down cleanup" test_compose_down_teardown

test_suite_end
