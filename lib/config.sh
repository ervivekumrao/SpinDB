#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
# ==============================================================================
# lib/config.sh - Safe Configuration & Property Management
# ==============================================================================

[[ -n "${_LIB_CONFIG_LOADED:-}" ]] && return 0
_LIB_CONFIG_LOADED=1

find_override_properties_file() {
  local candidates=(
    "${PROJECT_ROOT}/Database.properties.local"
    "${PROJECT_ROOT}/database.properties.local"
    "${PROJECT_ROOT}/config/Database.properties.local"
    "${PROJECT_ROOT}/config/database.properties.local"
    "${PROJECT_ROOT}/config/database.env"
  )

  for file in "${candidates[@]}"; do
    if [[ -f "${file}" ]]; then
      echo "${file}"
      return 0
    fi
  done
  return 1
}

find_base_properties_file() {
  local candidates=(
    "${PROJECT_ROOT}/Database.properties"
    "${PROJECT_ROOT}/database.properties"
    "${PROJECT_ROOT}/config/Database.properties"
    "${PROJECT_ROOT}/config/database.properties"
  )

  for file in "${candidates[@]}"; do
    if [[ -f "${file}" ]]; then
      echo "${file}"
      return 0
    fi
  done
  return 1
}

find_properties_file() {
  find_override_properties_file || find_base_properties_file
}

_extract_property_from_file() {
  local key="$1"
  local file="$2"
  [[ -f "${file}" ]] || return 1
  # Line-anchored key extraction, preserving "=" inside values, stripping Windows \
  awk -F '=' -v k="${key}" '$1 == k { sub(/^[^=]*=/, ""); gsub(/\r/, ""); print; exit }' "${file}"
}

generate_property_secret() {
  local key="${1:-SPINDB_SECRET}"
  if [[ -n "${!key+x}" ]]; then
    printf '%s\n' "${!key}"
    return 0
  fi
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -base64 36 | tr -d '\n'
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c 'import secrets; print(secrets.token_urlsafe(36), end="")'
  elif command -v python >/dev/null 2>&1; then
    python -c 'import secrets; print(secrets.token_urlsafe(36), end="")'
  else
    head -c 36 /dev/urandom | base64 | tr -d '\n'
  fi
}

get_property() {
  local key="$1"

  # Environment variables are the highest-precedence, CI-friendly override.
  if [[ -n "${!key+x}" ]]; then
    printf '%s\n' "${!key}"
    return 0
  fi

  # If caller explicitly pinned PROPERTIES_FILE, honor it strictly
  if [[ -n "${PROPERTIES_FILE:-}" ]]; then
    if [[ ! -f "${PROPERTIES_FILE}" ]]; then
      log_error "Configuration properties file not found: ${PROPERTIES_FILE}"
      return 1
    fi
    _extract_property_from_file "${key}" "${PROPERTIES_FILE}"
    return 0
  fi

  # Otherwise check local override first, falling back per-key to base Database.properties
  local override_file=""
  override_file="$(find_override_properties_file 2>/dev/null || true)"
  if [[ -n "${override_file}" ]]; then
    if awk -F '=' -v k="${key}" '$1 == k { found=1; exit } END { exit !found }' "${override_file}"; then
      _extract_property_from_file "${key}" "${override_file}"
      return 0
    fi
  fi

  local base_file=""
  base_file="$(find_base_properties_file 2>/dev/null || true)"
  if [[ -n "${base_file}" ]]; then
    _extract_property_from_file "${key}" "${base_file}"
    return 0
  fi

  log_error "Configuration properties file not found in ${PROJECT_ROOT}"
  return 1
}
