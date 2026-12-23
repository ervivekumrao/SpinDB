#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
# ==============================================================================
# lib/extras.sh - Branching, Migrations, Dev TLS Certs & MCP Launcher
# ==============================================================================

[[ -n "${_LIB_EXTRAS_LOADED:-}" ]] && return 0
_LIB_EXTRAS_LOADED=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${SCRIPT_DIR}/.." && pwd)}"

# shellcheck source=lib/logger.sh
source "${PROJECT_ROOT}/lib/logger.sh"
# shellcheck source=lib/port.sh
source "${PROJECT_ROOT}/lib/port.sh"
# shellcheck source=lib/snapshot.sh
source "${PROJECT_ROOT}/lib/snapshot.sh"

generate_dev_tls_cert() {
  local name="$1"
  local cert_dir="${2:-}"
  if [[ -z "${name}" ]]; then
    log_error "Instance name required for TLS cert generation."
    return 1
  fi
  if [[ -z "${cert_dir}" ]]; then
    local base="${XDG_DATA_HOME:-${HOME:-/tmp}/.local/share}/spindb/certs"
    cert_dir="${base}/${name}"
  fi
  (umask 077 && mkdir -p "${cert_dir}") || return 1
  chmod 0700 "${cert_dir}" 2>/dev/null || true

  local cert_file="${cert_dir}/server.crt"
  local key_file="${cert_dir}/server.key"
  if [[ -f "${cert_file}" && -f "${key_file}" ]]; then
    echo "${cert_dir}"
    return 0
  fi

  if command -v mkcert >/dev/null 2>&1; then
    mkcert -cert-file "${cert_file}" -key-file "${key_file}" localhost 127.0.0.1 "${name}" >/dev/null 2>&1 || return 1
    chmod 0600 "${key_file}" 2>/dev/null || true
    log_success "Generated mkcert dev TLS certificate in ${cert_dir}" >&2
  elif command -v openssl >/dev/null 2>&1; then
    openssl req -x509 -nodes -newkey rsa:2048 -days 365 \
      -subj "/CN=${name}" \
      -addext "subjectAltName=DNS:localhost,DNS:${name},IP:127.0.0.1" \
      -keyout "${key_file}" -out "${cert_file}" >/dev/null 2>&1 || return 1
    chmod 0600 "${key_file}" 2>/dev/null || true
    log_success "Generated self-signed dev TLS certificate in ${cert_dir}" >&2
  else
    log_error "Neither mkcert nor openssl found; cannot generate --tls certificates."
    return 1
  fi
  echo "${cert_dir}"
}

handle_branch_command() {
  local source_name=""
  local target_name=""
  local target_port=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      -p|--port)
        if [[ $# -lt 2 ]]; then
          log_error "Missing port after $1"
          return 1
        fi
        target_port="$2"
        shift 2
        ;;
      -h|--help)
        echo "Usage: spinctl branch <source-container> <new-branch-container> [-p PORT]"
        echo ""
        echo "Clones a running database container by snapshotting the source,"
        echo "launching a matching target container, and restoring the snapshot."
        return 0
        ;;
      *)
        if [[ -z "${source_name}" ]]; then
          source_name="$1"
        elif [[ -z "${target_name}" ]]; then
          target_name="$1"
        fi
        shift
        ;;
    esac
  done

  if [[ -z "${source_name}" || -z "${target_name}" ]]; then
    log_error "Usage: spinctl branch <source-container> <new-branch-container> [-p PORT]"
    return 1
  fi

  if ! "${CONTAINER_ENGINE}" inspect "${source_name}" >/dev/null 2>&1; then
    log_error "Source container '${source_name}' not found."
    return 1
  fi

  local engine image tag project
  engine="$("${CONTAINER_ENGINE}" inspect -f '{{index .Config.Labels "spindb.engine"}}' "${source_name}" 2>/dev/null || echo "")"
  engine="$(normalize_engine_name "${engine:-postgres}")"
  image="$("${CONTAINER_ENGINE}" inspect -f '{{.Config.Image}}' "${source_name}" 2>/dev/null || echo "")"
  tag="${image##*:}"
  [[ "${tag}" == "${image}" || -z "${tag}" ]] && tag="latest"
  project="$("${CONTAINER_ENGINE}" inspect -f '{{index .Config.Labels "spindb.project"}}' "${source_name}" 2>/dev/null || echo "")"

  local tmp_snap
  tmp_snap="branch-${source_name}-to-${target_name}-$$"
  log_info "Branching '${source_name}' (${engine}:${tag}) -> '${target_name}'..."
  snapshot_create "${source_name}" "${tmp_snap}" || return 1

  local launch_args=("-e" "${CONTAINER_ENGINE}" "-t" "${engine}" "-v" "${tag}" "-n" "${target_name}")
  [[ -n "${target_port}" ]] && launch_args+=("-p" "${target_port}")
  [[ -n "${project}" ]] && launch_args+=("--project" "${project}")

  if ! "${PROJECT_ROOT}/bin/spinctl" "${launch_args[@]}"; then
    snapshot_rm "${tmp_snap}" >/dev/null 2>&1 || true
    return 1
  fi

  local restore_rc=0
  snapshot_restore "${target_name}" "${tmp_snap}" || restore_rc=$?
  snapshot_rm "${tmp_snap}" >/dev/null 2>&1 || true
  if [[ ${restore_rc} -ne 0 ]]; then
    return "${restore_rc}"
  fi
  log_success "Database branch '${target_name}' created from '${source_name}'."
}

handle_migrate_command() {
  local target_name="${1:-}"
  local tool="${2:-}"
  shift 2 2>/dev/null || true

  if [[ "${target_name}" == "-h" || "${target_name}" == "--help" || -z "${target_name}" || -z "${tool}" ]]; then
    echo "Usage: spinctl migrate <container> <flyway|liquibase|prisma|alembic|goose> [tool-args...]"
    echo ""
    echo "Exports connection env vars from 'spinctl env <container>' and runs the migration tool."
    [[ "${target_name}" == "-h" || "${target_name}" == "--help" ]] && return 0 || return 1
  fi

  local env_lines
  env_lines="$(CONTAINER_ENGINE="${CONTAINER_ENGINE}" "${PROJECT_ROOT}/bin/spinctl" env "${target_name}")" || return 1
  local db_host="" db_port="" db_name="" db_user="" db_pass="" db_url="" jdbc_url=""
  while IFS='=' read -r k v; do
    case "${k}" in
      DATABASE_HOST) db_host="${v}" ;;
      DATABASE_PORT) db_port="${v}" ;;
      DATABASE_NAME) db_name="${v}" ;;
      DATABASE_USER) db_user="${v}" ;;
      DATABASE_PASSWORD) db_pass="${v}" ;;
      DATABASE_URL) db_url="${v}" ;;
      JDBC_URL) jdbc_url="${v}" ;;
    esac
  done <<< "${env_lines}"

  export DATABASE_HOST="${db_host}" DATABASE_PORT="${db_port}" DATABASE_NAME="${db_name}" \
         DATABASE_USER="${db_user}" DATABASE_PASSWORD="${db_pass}" DATABASE_URL="${db_url}" JDBC_URL="${jdbc_url}"

  if ! command -v "${tool,,}" >/dev/null 2>&1; then
    log_error "Migration tool '${tool}' not found in PATH."
    return 1
  fi

  case "${tool,,}" in
    flyway)
      if [[ $# -eq 0 ]]; then
        flyway "-url=${jdbc_url}" "-user=${db_user}" "-password=${db_pass}" migrate
      else
        flyway "-url=${jdbc_url}" "-user=${db_user}" "-password=${db_pass}" "$@"
      fi
      ;;
    liquibase)
      if [[ $# -eq 0 ]]; then
        liquibase "--url=${jdbc_url}" "--username=${db_user}" "--password=${db_pass}" update
      else
        liquibase "--url=${jdbc_url}" "--username=${db_user}" "--password=${db_pass}" "$@"
      fi
      ;;
    prisma)
      if [[ $# -eq 0 ]]; then
        prisma migrate deploy
      else
        prisma "$@"
      fi
      ;;
    alembic)
      if [[ $# -eq 0 ]]; then
        alembic upgrade head
      else
        alembic "$@"
      fi
      ;;
    goose)
      if [[ $# -eq 0 ]]; then
        goose up
      else
        goose "$@"
      fi
      ;;
    *)
      log_error "Unsupported migration tool '${tool}'. Supported: flyway, liquibase, prisma, alembic, goose."
      return 1
      ;;
  esac
}

launch_mcp_server() {
  local py_cmd=""
  if command -v python3 >/dev/null 2>&1; then
    py_cmd="python3"
  elif command -v python >/dev/null 2>&1; then
    py_cmd="python"
  else
    log_error "Python 3 is required for 'spinctl mcp'."
    return 1
  fi
  exec "${py_cmd}" "${PROJECT_ROOT}/studio/mcp_server.py" "$@"
}
