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
import json
import sys

path = sys.argv[1]
try:
    with open(path, "r", encoding="utf-8") as f:
        text = f.read()
except OSError as exc:
    print(f"ERROR|{exc}", file=sys.stderr)
    raise SystemExit(1)

network = "spindb-net"
services = []

if path.lower().endswith(".json"):
    try:
        document = json.loads(text)
    except json.JSONDecodeError as exc:
        print(f"ERROR|Invalid JSON: {exc}", file=sys.stderr)
        raise SystemExit(1)
    network = str(document.get("network", "spindb-net"))
    raw_services = document.get("services", document.get("databases", {}))
    if not isinstance(raw_services, dict):
        print("ERROR|services must be an object", file=sys.stderr)
        raise SystemExit(1)
    for name, raw in raw_services.items():
        if not isinstance(raw, dict):
            print(f"ERROR|Service {name} must be an object", file=sys.stderr)
            raise SystemExit(1)
        services.append({
            "name": str(raw.get("name", name)),
            "engine": str(raw.get("engine", raw.get("type", "postgres"))),
            "version": str(raw.get("version", "latest")),
            "port": str(raw.get("port", "")),
            "memory": str(raw.get("memory", "")),
            "cpus": str(raw.get("cpus", "")),
            "volume": str(raw.get("volume", raw.get("data_dir", ""))),
            "ttl": str(raw.get("ttl", "")),
            "seed": str(raw.get("seed", "")),
            "bind": str(raw.get("bind", "")),
            "depends_on": raw.get("depends_on", []),
            "env": raw.get("environment", raw.get("env", {})),
            "init_dir": str(raw.get("init_dir", "")),
            "healthcheck": str(raw.get("healthcheck", "")),
        })
else:
    lines = text.splitlines()

    in_services = False
    current = None
    services_indent = None
    svc_indent = None
    block_key = ""
    block_indent = 0

    def scalar(value):
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
            return value[1:-1]
        return value

    def strip_comment(raw):
        in_single = False
        in_double = False
        for index, char in enumerate(raw):
            if char == "'" and not in_double:
                in_single = not in_single
            elif char == '"' and not in_single:
                in_double = not in_double
            elif char == "#" and not in_single and not in_double:
                return raw[:index]
        return raw

    for raw in lines:
        clean = strip_comment(raw).rstrip()
        if not clean.strip():
            continue
        indent = len(clean) - len(clean.lstrip(" "))
        content = clean.strip()

        if indent == 0:
            if content.startswith("network:"):
                network = scalar(content.split(":", 1)[1]) or "spindb-net"
                in_services = False
                continue
            if content.startswith("services:") or content.startswith("databases:"):
                in_services = True
                services_indent = indent
                continue
            in_services = False
            continue

        if not in_services:
            continue

        if block_key and indent > block_indent:
            if block_key == "depends_on" and content.startswith("-"):
                item = scalar(content[1:].strip())
                if item:
                    current["depends_on"].append(item)
                continue
            if block_key == "env":
                if content.startswith("-"):
                    item = scalar(content[1:].strip())
                    if "=" in item:
                        env_key, env_value = item.split("=", 1)
                        current["env"][scalar(env_key)] = scalar(env_value)
                elif ":" in content:
                    env_key, env_value = content.split(":", 1)
                    current["env"][scalar(env_key)] = scalar(env_value)
                elif "=" in content:
                    env_key, env_value = content.split("=", 1)
                    current["env"][scalar(env_key)] = scalar(env_value)
                continue

        if svc_indent is None or indent <= svc_indent:
            if content.endswith(":"):
                svc_indent = indent
                block_key = ""
                name = scalar(content[:-1])
                current = {
                    "name": name,
                    "engine": "postgres",
                    "version": "latest",
                    "port": "",
                    "memory": "",
                    "cpus": "",
                    "volume": "",
                    "ttl": "",
                    "seed": "",
                    "bind": "",
                    "depends_on": [],
                    "env": {},
                    "init_dir": "",
                    "healthcheck": "",
                }
                services.append(current)
                continue

        if current is None or ":" not in content:
            continue
        key, raw_value = content.split(":", 1)
        key = key.strip()
        raw_value = raw_value.strip()
        value = scalar(raw_value)
        if key not in ("depends_on", "env", "environment"):
            block_key = ""
        if key in ("type", "engine"):
            current["engine"] = value
        elif key in ("name", "container_name"):
            if value:
                current["name"] = value
        elif key in ("init_dir", "init-dir"):
            current["init_dir"] = value
        elif key == "depends_on":
            current["depends_on"] = [] if not value else [item.strip() for item in value.strip("[]").split(",") if item.strip()]
            block_key = "depends_on"
            block_indent = indent
        elif key in ("env", "environment"):
            current["env"] = {}
            block_key = "env"
            block_indent = indent
            if raw_value.startswith("["):
                try:
                    current["env"] = {item.split("=", 1)[0]: item.split("=", 1)[1] for item in json.loads(raw_value) if "=" in item}
                except json.JSONDecodeError:
                    pass
        elif key in ("healthcheck", "health_check"):
            current["healthcheck"] = value
        elif key in current:
            current[key] = value

print(f"NET|{network}")
for s in services:
    dependencies = s["depends_on"]
    if isinstance(dependencies, str):
        dependencies = [dependencies]
    dependencies = ",".join(str(item) for item in dependencies)
    env = s["env"]
    if isinstance(env, list):
        env_items = [str(item) for item in env]
    elif isinstance(env, dict):
        env_items = [f"{key}={value}" for key, value in env.items()]
    else:
        env_items = []
    env_value = ";".join(env_items)
    print(
        "SVC|" + "|".join([
            s["name"], s["engine"], s["version"], s["port"],
            s["memory"], s["cpus"], s["volume"], s["ttl"], s["seed"], s["bind"],
            dependencies, env_value, s["init_dir"], s["healthcheck"]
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

  local ordered_services=()
  local remaining=("${svc_lines[@]}")
  local service_name
  local progress
  while [[ ${#remaining[@]} -gt 0 ]]; do
    progress=false
    local next_remaining=()
    for line in "${remaining[@]}"; do
      IFS='|' read -r s_name s_engine s_ver s_port s_mem s_cpus s_vol s_ttl s_seed s_bind s_depends s_env s_init s_health <<< "${line}"
      local dependencies_ready=true
      local dep
      if [[ -n "${s_depends}" ]]; then
        IFS=',' read -r -a dep_list <<< "${s_depends}"
        for dep in "${dep_list[@]}"; do
          dep="${dep//[[:space:]]/}"
          local ready=false
          for ordered_line in "${ordered_services[@]}"; do
            IFS='|' read -r ordered_name _ <<< "${ordered_line}"
            [[ "${ordered_name}" == "${dep}" ]] && ready=true
          done
          [[ "${ready}" == "true" ]] || dependencies_ready=false
        done
      fi
      if [[ "${dependencies_ready}" == "true" ]]; then
        ordered_services+=("${line}")
        progress=true
      else
        next_remaining+=("${line}")
      fi
    done
    if [[ "${progress}" == "false" ]]; then
      log_error "Circular or unresolved depends_on entry in '${stack_file}'."
      return 1
    fi
    remaining=("${next_remaining[@]}")
  done

  for line in "${ordered_services[@]}"; do
    IFS='|' read -r s_name s_engine s_ver s_port s_mem s_cpus s_vol s_ttl s_seed s_bind s_depends s_env s_init s_health <<< "${line}"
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
    if [[ -n "${s_init}" ]]; then
      if [[ "${s_init}" != /* ]]; then
        s_init="${stack_dir}/${s_init}"
      fi
      args+=("--init-dir" "${s_init}")
    fi
    if [[ -n "${s_env}" ]]; then
      IFS=';' read -r -a env_list <<< "${s_env}"
      for env_entry in "${env_list[@]}"; do
        [[ -n "${env_entry}" ]] && args+=("--env" "${env_entry}")
      done
    fi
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

compose_validate() {
  local stack_file="$1"
  local parsed
  parsed="$(_parse_spindb_stack_tsv "${stack_file}")" || return 1
  local names=()
  local engines=()
  local duplicates=false
  local row
  while IFS= read -r row; do
    if [[ "${row}" == SVC\|* ]]; then
      IFS='|' read -r s_name s_engine _ <<< "${row#SVC|}"
      if [[ -z "${s_name}" || -z "${s_engine}" ]]; then
        log_error "Every service requires a name and engine."
        return 1
      fi
      local existing
      for existing in "${names[@]}"; do
        if [[ "${existing}" == "${s_name}" ]]; then
          duplicates=true
        fi
      done
      names+=("${s_name}")
      engines+=("${s_engine}")
    fi
  done <<< "${parsed}"
  if [[ "${duplicates}" == "true" ]]; then
    log_error "Duplicate service names found in '${stack_file}'."
    return 1
  fi
  if [[ ${#names[@]} -eq 0 ]]; then
    log_error "No services defined in '${stack_file}'."
    return 1
  fi
  log_success "Validated ${#names[@]} service(s) in '${stack_file}'."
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
    validate|check)
      compose_validate "${stack_file}"
      ;;
    *)
      log_error "Unknown compose action: ${action}"
      return 1
      ;;
  esac
}
