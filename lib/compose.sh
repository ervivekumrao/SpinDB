#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
# ==============================================================================
# lib/compose.sh - Multi-Database Stack Orchestration (spindb.yaml)
# ==============================================================================

[[ -n "${_LIB_COMPOSE_LOADED:-}" ]] && return 0
_LIB_COMPOSE_LOADED=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${SCRIPT_DIR}/.." && pwd)}"

# shellcheck source=lib/logger.sh
source "${PROJECT_ROOT}/lib/logger.sh"

find_compose_file() {
  local explicit="${1:-}"
  if [[ -n "${explicit}" ]]; then
    if [[ -f "${explicit}" ]]; then
      echo "${explicit}"
      return 0
    fi
    return 1
  fi

  local candidates=("spindb.yaml" "spindb.yml" "spindb.compose.yaml" "spindb.compose.yml")
  for f in "${candidates[@]}"; do
    if [[ -f "${f}" ]]; then
      echo "${f}"
      return 0
    fi
  done
  return 1
}

_parse_spindb_stack_tsv() {
  local stack_file="$1"
  local py_cmd="python3"
  command -v python3 >/dev/null 2>&1 || py_cmd="python"

  "${py_cmd}" - "${stack_file}" <<'PY'
import sys

path = sys.argv[1]
with open(path, "r", encoding="utf-8") as f:
    lines = f.readlines()

network = "spindb-net"
services = []
in_services = False
current = None
services_indent = None
svc_indent = None

for raw in lines:
    stripped_nl = raw.rstrip("\r\n")
    # Strip inline comments unless quoted
    clean = stripped_nl
    if "#" in clean:
        in_s = in_d = False
        for idx, ch in enumerate(clean):
            if ch == "'" and not in_d:
                in_s = not in_s
            elif ch == '"' and not in_s:
                in_d = not in_d
            elif ch == "#" and not in_s and not in_d:
                clean = clean[:idx]
                break
    if not clean.strip():
        continue

    indent = len(clean) - len(clean.lstrip(" "))
    content = clean.strip()

    if indent == 0:
        if content.startswith("network:"):
            network = content.split(":", 1)[1].strip().strip('"').strip("'") or "spindb-net"
            in_services = False
            continue
        elif content.startswith("services:") or content.startswith("databases:"):
            in_services = True
            services_indent = indent
            continue
        else:
            in_services = False
            continue

    if not in_services:
        continue

    if svc_indent is None or indent <= (services_indent + 2 if indent <= (svc_indent or indent) else svc_indent):
        if content.endswith(":") and (svc_indent is None or indent <= svc_indent):
            svc_indent = indent
            svc_name = content[:-1].strip().strip('"').strip("'")
            current = {
                "name": svc_name,
                "engine": "postgres",
                "version": "latest",
                "port": "",
                "memory": "",
                "cpus": "",
                "volume": "",
                "ttl": "",
                "seed": "",
                "bind": "",
            }
            services.append(current)
            continue

    if current is not None and ":" in content:
        k, v = content.split(":", 1)
        k = k.strip()
        v = v.strip().strip('"').strip("'")
        if k in ("type", "engine"):
            current["engine"] = v
        elif k in ("name", "container_name"):
            if v:
                current["name"] = v
        elif k in current:
            current[k] = v

print(f"NET|{network}")
for s in services:
    print(
        "SVC|" + "|".join([
            s["name"], s["engine"], s["version"], s["port"],
            s["memory"], s["cpus"], s["volume"], s["ttl"], s["seed"], s["bind"]
        ])
    )
PY
}

compose_up() {
  local stack_file="$1"
  local spinctl_bin="${PROJECT_ROOT}/bin/spinctl"

  local parsed
  parsed="$(_parse_spindb_stack_tsv "${stack_file}")"

  local stack_net="spindb-net"
  local svc_lines=()
  while IFS= read -r row; do
    if [[ "${row}" == NET\|* ]]; then
      stack_net="${row#NET|}"
    elif [[ "${row}" == SVC\|* ]]; then
      svc_lines+=("${row#SVC|}")
    fi
  done <<< "${parsed}"

  if [[ ${#svc_lines[@]} -eq 0 ]]; then
    log_error "No services defined in '${stack_file}'."
    return 1
  fi

  log_info "Bringing up SpinDB stack from '${stack_file}' (Network: ${stack_net})..."
  if ! "${CONTAINER_ENGINE}" network inspect "${stack_net}" >/dev/null 2>&1; then
    "${CONTAINER_ENGINE}" network create "${stack_net}" >/dev/null 2>&1 || true
  fi

  local stack_dir
  stack_dir="$(cd "$(dirname "${stack_file}")" && pwd)"
  local stack_project
  stack_project="$(basename "${stack_file}")"
  stack_project="${stack_project%.*}"

  for line in "${svc_lines[@]}"; do
    IFS='|' read -r s_name s_engine s_ver s_port s_mem s_cpus s_vol s_ttl s_seed s_bind <<< "${line}"
    if [[ -z "${s_name}" || -z "${s_engine}" ]]; then
      log_error "Invalid service entry in '${stack_file}'. Both name and engine are required."
      return 1
    fi
    if [[ -n "${s_port}" && ! "${s_port}" =~ ^[0-9]+$ ]]; then
      log_error "Invalid port '${s_port}' for service '${s_name}'."
      return 1
    fi
    local args=("-e" "${CONTAINER_ENGINE}" "-t" "${s_engine}" "-n" "${s_name}" "--network" "${stack_net}" "--project" "${stack_project}")
    [[ -n "${s_ver}" && "${s_ver}" != "latest" ]] && args+=("-v" "${s_ver}")
    [[ -n "${s_port}" ]] && args+=("-p" "${s_port}")
    [[ -n "${s_mem}" ]] && args+=("-m" "${s_mem}")
    [[ -n "${s_cpus}" ]] && args+=("--cpus" "${s_cpus}")
    [[ -n "${s_vol}" ]] && args+=("-d" "${s_vol}")
    [[ -n "${s_ttl}" ]] && args+=("--ttl" "${s_ttl}")
    [[ -n "${s_bind}" ]] && args+=("-b" "${s_bind}")
    if [[ -n "${s_seed}" ]]; then
      if [[ "${s_seed}" != /* ]]; then
        s_seed="${stack_dir}/${s_seed}"
      fi
      args+=("--seed" "${s_seed}")
    fi

    log_info "Provisioning service '${s_name}' (${s_engine})..."
    "${spinctl_bin}" "${args[@]}"
  done

  log_success "SpinDB stack '${stack_file}' is up and running on network '${stack_net}'."
}

compose_down() {
  local stack_file="$1"
  local parsed
  parsed="$(_parse_spindb_stack_tsv "${stack_file}")"

  local stack_net="spindb-net"
  local svc_names=()
  while IFS= read -r row; do
    if [[ "${row}" == NET\|* ]]; then
      stack_net="${row#NET|}"
    elif [[ "${row}" == SVC\|* ]]; then
      local rest="${row#SVC|}"
      svc_names+=("${rest%%|*}")
    fi
  done <<< "${parsed}"

  log_info "Tearing down SpinDB stack from '${stack_file}'..."
  local i
  for (( i=${#svc_names[@]}-1; i>=0; i-- )); do
    local s_name="${svc_names[$i]}"
    if "${CONTAINER_ENGINE}" inspect "${s_name}" >/dev/null 2>&1; then
      log_info "Removing service '${s_name}'..."
      "${CONTAINER_ENGINE}" rm -f "${s_name}" >/dev/null 2>&1 || true
    fi
  done

  if "${CONTAINER_ENGINE}" network inspect "${stack_net}" >/dev/null 2>&1; then
    "${CONTAINER_ENGINE}" network rm "${stack_net}" >/dev/null 2>&1 || true
  fi

  log_success "SpinDB stack '${stack_file}' stopped and removed."
}

compose_status() {
  local stack_file="$1"
  local parsed
  parsed="$(_parse_spindb_stack_tsv "${stack_file}")"

  local svc_names=()
  while IFS= read -r row; do
    if [[ "${row}" == SVC\|* ]]; then
      local rest="${row#SVC|}"
      svc_names+=("${rest%%|*}")
    fi
  done <<< "${parsed}"

  if [[ ${#svc_names[@]} -eq 0 ]]; then
    log_warn "No services defined in '${stack_file}'."
    return 0
  fi

  for s_name in "${svc_names[@]}"; do
    "${CONTAINER_ENGINE}" ps -a --filter "name=^${s_name}$" --format "table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}"
  done
}

handle_compose_command() {
  local action="$1"
  shift || true

  if [[ "${action}" == "compose" ]]; then
    action="${1:-up}"
    shift || true
  fi

  local stack_arg=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -f|--file)
        if [[ $# -lt 2 ]]; then
          log_error "Missing file path after $1"
          return 1
        fi
        stack_arg="$2"
        shift 2
        ;;
      -h|--help)
        echo "Usage: spinctl <up|down|compose> [-f spindb.yaml]"
        echo ""
        echo "Examples:"
        echo "  spinctl up                     # Launch services from ./spindb.yaml"
        echo "  spinctl down                   # Stop & remove stack services"
        echo "  spinctl compose status -f app.yaml"
        return 0
        ;;
      *)
        if [[ -z "${stack_arg}" && -f "$1" ]]; then
          stack_arg="$1"
        fi
        shift 1
        ;;
    esac
  done

  local stack_file
  if ! stack_file="$(find_compose_file "${stack_arg}")"; then
    log_error "Stack manifest not found (${stack_arg:-spindb.yaml / spindb.yml})."
    return 1
  fi

  case "${action,,}" in
    up|start)
      compose_up "${stack_file}"
      ;;
    down|stop|rm)
      compose_down "${stack_file}"
      ;;
    status|ps)
      compose_status "${stack_file}"
      ;;
    *)
      log_error "Unknown compose action: ${action}"
      return 1
      ;;
  esac
}
