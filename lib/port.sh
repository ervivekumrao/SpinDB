#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
# ==============================================================================
# lib/port.sh - Port Discovery, Conflict Detection & Dynamic Naming Subsystem
# ==============================================================================

[[ -n "${_LIB_PORT_LOADED:-}" ]] && return 0
_LIB_PORT_LOADED=1

normalize_engine_name() {
  local engine="${1,,}"
  if [[ -f "${ENGINE_CATALOG_FILE:-}" ]] && command -v normalize_catalog_engine >/dev/null 2>&1; then
    engine="$(normalize_catalog_engine "${engine}")"
  fi
  case "${engine}" in
    mysql) echo "mysql" ;;
    mariadb) echo "mariadb" ;;
    postgres|postgresql) echo "postgres" ;;
    pgvector) echo "pgvector" ;;
    postgis) echo "postgis" ;;
    timescaledb|timescale) echo "timescaledb" ;;
    mssql|"sql server"|sqlserver) echo "mssql" ;;
    oracle) echo "oracle" ;;
    mongodb|mongo) echo "mongodb" ;;
    db2|ibmdb2) echo "db2" ;;
    redis) echo "redis" ;;
    valkey) echo "valkey" ;;
    libsql|sqld|turso) echo "libsql" ;;
    clickhouse) echo "clickhouse" ;;
    cockroach|cockroachdb) echo "cockroach" ;;
    snowflake) echo "snowflake" ;;
    databricks|spark-delta|delta-lake) echo "databricks" ;;
    duckdb) echo "duckdb" ;;
    *) echo "${engine// /-}" ;;
  esac
}

get_default_port_for_engine() {
  local engine="${1,,}"
  if [[ -f "${ENGINE_CATALOG_FILE:-}" ]] && command -v normalize_catalog_engine >/dev/null 2>&1 && command -v get_catalog_engine_field >/dev/null 2>&1; then
    engine="$(normalize_catalog_engine "${engine}")"
    local catalog_port
    catalog_port="$(get_catalog_engine_field "${engine}" "defaultPort")"
    if [[ "${catalog_port}" =~ ^[0-9]+$ ]]; then
      echo "${catalog_port}"
      return 0
    fi
  fi
  case "${engine}" in
    mysql|mariadb) echo 3306 ;;
    postgres|postgresql|pgvector|postgis|timescaledb|timescale) echo 5432 ;;
    mssql|"sql server"|sqlserver) echo 1433 ;;
    oracle) echo 1521 ;;
    mongodb|mongo) echo 27017 ;;
    redis) echo 6379 ;;
    valkey) echo 6380 ;;
    libsql|sqld|turso) echo 8089 ;;
    clickhouse) echo 8123 ;;
    cockroach|cockroachdb) echo 26257 ;;
    snowflake) echo 8080 ;;
    db2|ibmdb2) echo 50000 ;;
    databricks|spark-delta|delta-lake) echo 10000 ;;
    duckdb) echo 8088 ;;
    *) echo 3306 ;;
  esac
}

get_secondary_port_for_engine() {
  local engine="${1,,}"
  if [[ -f "${ENGINE_CATALOG_FILE:-}" ]] && command -v normalize_catalog_engine >/dev/null 2>&1 && command -v get_catalog_engine_field >/dev/null 2>&1; then
    engine="$(normalize_catalog_engine "${engine}")"
    local catalog_port
    catalog_port="$(get_catalog_engine_field "${engine}" "secondaryPort")"
    if [[ "${catalog_port}" =~ ^[0-9]+$ ]]; then
      echo "${catalog_port}"
      return 0
    fi
  fi
  case "${engine}" in
    clickhouse) echo 9000 ;;
    cockroach|cockroachdb) echo 8080 ;;
    databricks|spark-delta|delta-lake) echo 4040 ;;
    *) echo "" ;;
  esac
}

find_container_by_port() {
  local target_port="$1"
  if [[ -z "${CONTAINER_ENGINE:-}" ]]; then
    return 1
  fi

  local all_cids
  all_cids="$("${CONTAINER_ENGINE}" ps -a -q 2>/dev/null || true)"
  if [[ -z "${all_cids}" ]]; then
    return 1
  fi

  local cid_list=()
  while IFS= read -r cid; do
    [[ -n "${cid}" ]] && cid_list+=("${cid}")
  done <<< "${all_cids}"
  [[ ${#cid_list[@]} -eq 0 ]] && return 1

  # shellcheck disable=SC2016
  while IFS='|' read -r cname cstatus cports; do
    cname="${cname#/}"
    for p in ${cports}; do
      if [[ "${p}" == "${target_port}" ]]; then
        echo "${cname}|${cstatus}"
        return 0
      fi
    done
  done < <("${CONTAINER_ENGINE}" inspect --format '{{.Name}}|{{.State.Status}}|{{range $p, $b := .HostConfig.PortBindings}}{{range $b}}{{.HostPort}} {{end}}{{end}}' "${cid_list[@]}" 2>/dev/null || true)

  return 1
}

is_port_in_use() {
  local port="$1"
  local host_ip="${2:-127.0.0.1}"
  local probe_ip="${host_ip}"
  if [[ "${probe_ip}" == "0.0.0.0" || "${probe_ip}" == "::" ]]; then
    probe_ip="127.0.0.1"
  fi

  # 1. Check if mapped to any container (running or stopped)
  if find_container_by_port "${port}" >/dev/null 2>&1; then
    return 0
  fi

  # 2. Check if listening on host TCP socket
  if timeout 1 bash -c "</dev/tcp/${probe_ip}/${port}" 2>/dev/null; then
    return 0
  fi

  return 1
}

_snapshot_bound_container_ports() {
  if [[ -z "${CONTAINER_ENGINE:-}" ]]; then
    return 0
  fi

  local all_cids
  all_cids="$("${CONTAINER_ENGINE}" ps -a -q 2>/dev/null || true)"
  if [[ -z "${all_cids}" ]]; then
    return 0
  fi

  local cid_list=()
  while IFS= read -r cid; do
    [[ -n "${cid}" ]] && cid_list+=("${cid}")
  done <<< "${all_cids}"
  [[ ${#cid_list[@]} -eq 0 ]] && return 0

  # shellcheck disable=SC2016
  "${CONTAINER_ENGINE}" inspect --format '{{range $p, $b := .HostConfig.PortBindings}}{{range $b}}{{.HostPort}} {{end}}{{end}}' "${cid_list[@]}" 2>/dev/null | tr ' ' '\n' | grep -E '^[0-9]+$' | sort -u || true
}

auto_allocate_port() {
  local base_port="$1"
  local host_ip="${2:-127.0.0.1}"
  local candidate="${base_port}"
  local max_probe=$((base_port + 200))
  local probe_ip="${host_ip}"
  if [[ "${probe_ip}" == "0.0.0.0" || "${probe_ip}" == "::" ]]; then
    probe_ip="127.0.0.1"
  fi

  # Snapshot all bound container ports once to avoid O(200 * N) inspect loops.
  local -A bound_ports=()
  local bp
  while IFS= read -r bp; do
    [[ -n "${bp}" ]] && bound_ports["${bp}"]=1
  done < <(_snapshot_bound_container_ports)

  while [[ "${candidate}" -le "${max_probe}" ]]; do
    if [[ -z "${bound_ports[${candidate}]+x}" ]] && ! timeout 1 bash -c "</dev/tcp/${probe_ip}/${candidate}" 2>/dev/null; then
      echo "${candidate}"
      return 0
    fi
    ((candidate++))
  done

  log_error "Could not find an unoccupied port between ${base_port} and ${max_probe} on ${host_ip}."
  return 1
}

show_port_conflict_error() {
  local port="$1"
  local engine="$2"
  local host_ip="${3:-127.0.0.1}"
  local container_info
  container_info="$(find_container_by_port "${port}" 2>/dev/null || true)"

  printf "\n" >&2
  if [[ -n "${container_info}" ]]; then
    local cname="${container_info%%|*}"
    local cstatus="${container_info##*|}"
    log_error "Port ${port} is already assigned to container '${cname}' (Status: ${cstatus})!"
    printf "\n%bAvailable Options & Next Steps:%b\n" "${CLR_BOLD}" "${CLR_RESET}" >&2
    printf "  1. %bAutomatic Allocation:%b Omit '-p' to let SpinDB automatically assign the next available port:\n" "${CLR_GREEN}" "${CLR_RESET}" >&2
    printf "       ./bin/spinctl -t %s\n" "${engine}" >&2
    printf "  2. %bUse a Different Port:%b Specify an unoccupied port:\n" "${CLR_GREEN}" "${CLR_RESET}" >&2
    printf "       ./bin/spinctl -t %s -p <port>\n" "${engine}" >&2
    if [[ "${cstatus}" == "running" ]]; then
      printf "  3. %bStop Conflicting Container:%b If '%s' is no longer needed:\n" "${CLR_GREEN}" "${CLR_RESET}" "${cname}" >&2
      printf "       ./bin/spinctl stop %s\n" "${cname}" >&2
      printf "  4. %bView Existing Container Status / Logs:%b\n" "${CLR_GREEN}" "${CLR_RESET}" >&2
      printf "       ./bin/spinctl status %s\n" "${cname}" >&2
      printf "       ./bin/spinctl logs %s\n" "${cname}" >&2
    else
      printf "  3. %bRemove Stopped Container:%b Free port %s by removing the existing container:\n" "${CLR_GREEN}" "${CLR_RESET}" "${port}" >&2
      printf "       ./bin/spinctl rm %s\n" "${cname}" >&2
      printf "  4. %bRestart Existing Container:%b Reuse the existing instance:\n" "${CLR_GREEN}" "${CLR_RESET}" >&2
      printf "       ./bin/spinctl start %s\n" "${cname}" >&2
    fi
  else
    log_error "Host port ${port} on ${host_ip} is already occupied by an active host service!"
    printf "\n%bAvailable Options & Next Steps:%b\n" "${CLR_BOLD}" "${CLR_RESET}" >&2
    printf "  1. %bAutomatic Allocation:%b Omit '-p' to let SpinDB automatically assign the next available port:\n" "${CLR_GREEN}" "${CLR_RESET}" >&2
    printf "       ./bin/spinctl -t %s\n" "${engine}" >&2
    printf "  2. %bUse a Different Port:%b Specify an unoccupied port:\n" "${CLR_GREEN}" "${CLR_RESET}" >&2
    printf "       ./bin/spinctl -t %s -p <port>\n" "${engine}" >&2
    printf "  3. %bIdentify Host Process:%b Find and manage the service bound to port %s:\n" "${CLR_GREEN}" "${CLR_RESET}" "${port}" >&2
    printf "       lsof -i :%s  or  ss -tulpn | grep :%s\n" "${port}" "${port}" >&2
  fi
  printf "\n" >&2
}

resolve_instance_name() {
  local engine="$1"
  local port="$2"
  local explicit_name="$3"
  local version="${4:-}"

  if [[ -n "${explicit_name}" ]]; then
    echo "${explicit_name}"
  elif [[ -n "${version}" && "${version,,}" != "latest" ]]; then
    local clean_ver="${version//[\/:@ ]/-}"
    clean_ver="${clean_ver##[-.]}"
    clean_ver="${clean_ver%%[-.]}"
    echo "$(normalize_engine_name "${engine}")-${clean_ver}-${port}"
  else
    echo "$(normalize_engine_name "${engine}")-${port}"
  fi
}
