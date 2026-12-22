#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.

[[ -n "${_LIB_CATALOG_LOADED:-}" ]] && return 0
_LIB_CATALOG_LOADED=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CATALOG_PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${SCRIPT_DIR}/.." && pwd)}"
ENGINE_CATALOG_FILE="${CATALOG_PROJECT_ROOT}/config/engine-catalog.json"

_catalog_python() {
  command -v python3 >/dev/null 2>&1 && echo python3 || echo python
}

# In-memory cache populated once per shell process to avoid repeated Python spawns.
_CATALOG_CACHE_READY=0
_CATALOG_ORDER=()
declare -gA _CAT_ALIASES=()
declare -gA _CAT_FIELDS=()

_ensure_catalog_loaded() {
  if [[ "${_CATALOG_CACHE_READY}" -eq 1 ]]; then
    return 0
  fi
  if [[ ! -f "${ENGINE_CATALOG_FILE}" ]]; then
    return 1
  fi

  local py_cmd
  py_cmd="$(_catalog_python)"
  local row
  while IFS=$'\t' read -r kind a b c; do
    case "${kind}" in
      E)
        _CATALOG_ORDER+=("${a}")
        _CAT_ALIASES["${a}"]="${a}"
        ;;
      A)
        _CAT_ALIASES["${a}"]="${b}"
        ;;
      F)
        _CAT_FIELDS["${a}:${b}"]="${c}"
        ;;
    esac
  done < <("${py_cmd}" - "${ENGINE_CATALOG_FILE}" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as handle:
    engines = json.load(handle)["engines"]

for canonical, definition in engines.items():
    cname = canonical.lower().strip()
    print(f"E\t{cname}\t\t")
    for alias in definition.get("aliases", []):
        print(f"A\t{str(alias).lower().strip()}\t{cname}\t")
    for field, value in definition.items():
        if value is None:
            continue
        if isinstance(value, (dict, list)):
            out = json.dumps(value)
        else:
            out = str(value)
        print(f"F\t{cname}\t{field}\t{out}")
PY
  )

  _CATALOG_CACHE_READY=1
  return 0
}

normalize_catalog_engine() {
  local requested="${1:-}"
  requested="${requested,,}"
  requested="${requested#"${requested%%[![:space:]]*}"}"
  requested="${requested%"${requested##*[![:space:]]}"}"

  if _ensure_catalog_loaded && [[ -n "${_CAT_ALIASES[${requested}]+x}" ]]; then
    printf '%s\n' "${_CAT_ALIASES[${requested}]}"
    return 0
  fi
  printf '%s\n' "${requested}"
}

get_catalog_engine_field() {
  local engine
  engine="$(normalize_catalog_engine "$1")"
  local field="${2:-}"
  if _ensure_catalog_loaded; then
    local key="${engine}:${field}"
    if [[ -n "${_CAT_FIELDS[${key}]+x}" ]]; then
      printf '%s\n' "${_CAT_FIELDS[${key}]}"
    fi
    return 0
  fi
  return 1
}

list_catalog_engines() {
  if _ensure_catalog_loaded; then
    local engine
    for engine in "${_CATALOG_ORDER[@]}"; do
      printf '%s\n' "${engine}"
    done
  fi
}
