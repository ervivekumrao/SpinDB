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

_compose_python() {
  if command -v python3 >/dev/null 2>&1; then
    echo "python3"
  elif command -v python >/dev/null 2>&1; then
    echo "python"
  else
    log_error "Python 3 is required to parse SpinDB compose stack manifests."
    return 1
  fi
}

_parse_spindb_stack_json() {
  local stack_file="$1"
  local py_cmd
  py_cmd="$(_compose_python)" || return 1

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
    if not isinstance(document, dict):
        print("ERROR|Root JSON value must be an object", file=sys.stderr)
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
        raw_deps = raw.get("depends_on", [])
        if isinstance(raw_deps, str):
            deps = [raw_deps] if raw_deps.strip() else []
        elif isinstance(raw_deps, list):
            deps = [str(item).strip() for item in raw_deps if str(item).strip()]
        else:
            deps = []
        raw_env = raw.get("environment", raw.get("env", {}))
        if isinstance(raw_env, list):
            env_map = {}
            for item in raw_env:
                s_item = str(item)
                if "=" in s_item:
                    k, v = s_item.split("=", 1)
                    env_map[k] = v
        elif isinstance(raw_env, dict):
            env_map = {str(k): str(v) for k, v in raw_env.items()}
        else:
            env_map = {}
        services.append({
            "name": str(raw.get("name", name)),
            "engine": str(raw.get("engine", raw.get("type", "postgres"))),
            "version": str(raw.get("version", "latest")),
            "port": "" if raw.get("port") is None else str(raw.get("port", "")),
            "memory": str(raw.get("memory", "")),
            "cpus": str(raw.get("cpus", "")),
            "volume": str(raw.get("volume", raw.get("data_dir", ""))),
            "ttl": str(raw.get("ttl", "")),
            "seed": str(raw.get("seed", "")),
            "bind": str(raw.get("bind", "")),
            "depends_on": deps,
            "env": env_map,
            "init_dir": str(raw.get("init_dir", "")),
            "healthcheck": str(raw.get("healthcheck", raw.get("health_check", ""))),
        })
else:
    lines = text.splitlines()

    in_services = False
    current = None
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

print(json.dumps({"network": network, "services": services}))
PY
}

# Compatibility TSV serializer wrapping the canonical JSON parser.
_parse_spindb_stack_tsv() {
  local stack_file="$1"
  local py_cmd
  py_cmd="$(_compose_python)" || return 1
  local stack_json
  stack_json="$(_parse_spindb_stack_json "${stack_file}")" || return 1

  printf '%s' "${stack_json}" | "${py_cmd}" -c '
import json, sys
doc = json.load(sys.stdin)
net = doc.get("network", "spindb-net")
print("NET|" + str(net))
for s in doc.get("services", []):
    deps = ",".join(str(x) for x in s.get("depends_on", []))
    env_items = [f"{k}={v}" for k, v in s.get("env", {}).items()]
    print("SVC|" + "|".join([
        s.get("name", ""), s.get("engine", ""), s.get("version", ""), s.get("port", ""),
        s.get("memory", ""), s.get("cpus", ""), s.get("volume", ""), s.get("ttl", ""),
        s.get("seed", ""), s.get("bind", ""), deps, ";".join(env_items),
        s.get("init_dir", ""), s.get("healthcheck", "")
    ]))
'
}

_resolve_stack_order_json() {
  local stack_json="$1"
  local py_cmd
  py_cmd="$(_compose_python)" || return 1

  printf '%s' "${stack_json}" | "${py_cmd}" -c '
import json, sys
doc = json.load(sys.stdin)
services = doc.get("services", [])
if not services:
    print("No services defined in stack manifest.", file=sys.stderr)
    raise SystemExit(1)

seen = set()
by_name = {}
for s in services:
    name = s.get("name", "")
    engine = s.get("engine", "")
    port = s.get("port", "")
    if not name or not engine:
        print("Every service requires a name and engine.", file=sys.stderr)
        raise SystemExit(1)
    if name in seen:
        print(f"Duplicate service name: {name}", file=sys.stderr)
        raise SystemExit(1)
    if port and not str(port).isdigit():
        print(f"Invalid port \"{port}\" for service \"{name}\".", file=sys.stderr)
        raise SystemExit(1)
    seen.add(name)
    by_name[name] = s

ordered = []
ordered_names = set()
remaining = list(services)
while remaining:
    progress = False
    next_remaining = []
    for s in remaining:
        deps = [d for d in s.get("depends_on", []) if d]
        if all(d in ordered_names for d in deps):
            ordered.append(s)
            ordered_names.add(s["name"])
            progress = True
        else:
            missing = [d for d in deps if d not in by_name]
            if missing:
                sname = s["name"]
                missing_str = ", ".join(missing)
                print(f"Service {sname!r} depends on unknown service(s): {missing_str}", file=sys.stderr)
                raise SystemExit(1)
            next_remaining.append(s)
    if not progress:
        cycle_names = ", ".join(s["name"] for s in next_remaining)
        print(f"Circular depends_on detected involving: {cycle_names}", file=sys.stderr)
        raise SystemExit(1)
    remaining = next_remaining

print(json.dumps({"network": doc.get("network", "spindb-net"), "services": ordered}))
'
}

compose_up() {
  local stack_file="$1"
  local spinctl_bin="${PROJECT_ROOT}/bin/spinctl"
  local py_cmd
  py_cmd="$(_compose_python)" || return 1

  local raw_json ordered_json
  raw_json="$(_parse_spindb_stack_json "${stack_file}")" || return 1
  if ! ordered_json="$(_resolve_stack_order_json "${raw_json}")"; then
    log_error "Stack validation failed for '${stack_file}'."
    return 1
  fi

  local stack_net
  stack_net="$(printf '%s' "${ordered_json}" | "${py_cmd}" -c 'import json,sys; print(json.load(sys.stdin).get("network","spindb-net"))')"

  log_info "Bringing up SpinDB stack from '${stack_file}' (Network: ${stack_net})..."
  if ! "${CONTAINER_ENGINE}" network inspect "${stack_net}" >/dev/null 2>&1; then
    "${CONTAINER_ENGINE}" network create "${stack_net}" >/dev/null 2>&1 || true
  fi

  local stack_dir
  stack_dir="$(cd "$(dirname "${stack_file}")" && pwd)"
  local stack_project
  stack_project="$(basename "${stack_file}")"
  stack_project="${stack_project%.*}"

  # Stream each service's fields safely with NUL delimiters so values containing | or ; never corrupt parsing.
  local svc_count
  svc_count="$(printf '%s' "${ordered_json}" | "${py_cmd}" -c 'import json,sys; print(len(json.load(sys.stdin).get("services",[])))')"

  local idx
  for (( idx=0; idx<svc_count; idx++ )); do
    local args=()
    local s_name="" s_engine="" s_health=""
    local fields=()
    while IFS= read -r -d '' field; do
      fields+=("${field}")
    done < <(printf '%s' "${ordered_json}" | "${py_cmd}" -c '
import json, sys
s = json.load(sys.stdin)["services"][int(sys.argv[1])]
for key in ("name", "engine", "version", "port", "memory", "cpus", "volume", "ttl", "seed", "bind", "init_dir", "healthcheck"):
    sys.stdout.write(str(s.get(key, "")) + "\0")
for k, v in s.get("env", {}).items():
    sys.stdout.write(f"{k}={v}\0")
' "${idx}")

    s_name="${fields[0]:-}"
    s_engine="${fields[1]:-}"
    local s_ver="${fields[2]:-}"
    local s_port="${fields[3]:-}"
    local s_mem="${fields[4]:-}"
    local s_cpus="${fields[5]:-}"
    local s_vol="${fields[6]:-}"
    local s_ttl="${fields[7]:-}"
    local s_seed="${fields[8]:-}"
    local s_bind="${fields[9]:-}"
    local s_init="${fields[10]:-}"
    s_health="${fields[11]:-}"

    args=("-e" "${CONTAINER_ENGINE}" "-t" "${s_engine}" "-n" "${s_name}" "--network" "${stack_net}" "--project" "${stack_project}")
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
    if [[ ${#fields[@]} -gt 12 ]]; then
      local ei
      for (( ei=12; ei<${#fields[@]}; ei++ )); do
        [[ -n "${fields[$ei]}" ]] && args+=("--env" "${fields[$ei]}")
      done
    fi
    if [[ -n "${s_seed}" ]]; then
      if [[ "${s_seed}" != /* ]]; then
        s_seed="${stack_dir}/${s_seed}"
      fi
      args+=("--seed" "${s_seed}")
    fi
    if [[ -n "${s_health}" ]]; then
      log_warn "Service '${s_name}' specifies custom healthcheck '${s_health}', but SpinDB uses built-in engine readiness probes."
    fi

    log_info "Provisioning service '${s_name}' (${s_engine})..."
    "${spinctl_bin}" "${args[@]}"
  done

  log_success "SpinDB stack '${stack_file}' is up and running on network '${stack_net}'."
}

compose_down() {
  local stack_file="$1"
  local py_cmd
  py_cmd="$(_compose_python)" || return 1

  local raw_json ordered_json
  raw_json="$(_parse_spindb_stack_json "${stack_file}")" || return 1
  if ordered_json="$(_resolve_stack_order_json "${raw_json}" 2>/dev/null)"; then
    raw_json="${ordered_json}"
  fi

  local stack_net
  stack_net="$(printf '%s' "${raw_json}" | "${py_cmd}" -c 'import json,sys; print(json.load(sys.stdin).get("network","spindb-net"))')"

  local svc_names=()
  while IFS= read -r s_name; do
    [[ -n "${s_name}" ]] && svc_names+=("${s_name}")
  done < <(printf '%s' "${raw_json}" | "${py_cmd}" -c 'import json,sys
for s in reversed(json.load(sys.stdin).get("services", [])):
    print(s.get("name", ""))
')

  log_info "Tearing down SpinDB stack from '${stack_file}'..."
  local s_name
  for s_name in "${svc_names[@]}"; do
    if "${CONTAINER_ENGINE}" inspect "${s_name}" >/dev/null 2>&1; then
      log_info "Removing service '${s_name}'..."
      "${CONTAINER_ENGINE}" rm -f "${s_name}" >/dev/null 2>&1 || true
    fi
  done

  if "${CONTAINER_ENGINE}" network inspect "${stack_net}" >/dev/null 2>&1; then
    if ! "${CONTAINER_ENGINE}" network rm "${stack_net}" >/dev/null 2>&1; then
      log_warn "Network '${stack_net}' could not be removed (it may still have attached containers)."
    fi
  fi

  log_success "SpinDB stack '${stack_file}' stopped and removed."
}

compose_status() {
  local stack_file="$1"
  local py_cmd
  py_cmd="$(_compose_python)" || return 1

  local raw_json
  raw_json="$(_parse_spindb_stack_json "${stack_file}")" || return 1

  local svc_names=()
  while IFS= read -r s_name; do
    [[ -n "${s_name}" ]] && svc_names+=("${s_name}")
  done < <(printf '%s' "${raw_json}" | "${py_cmd}" -c 'import json,sys
for s in json.load(sys.stdin).get("services", []):
    print(s.get("name", ""))
')

  if [[ ${#svc_names[@]} -eq 0 ]]; then
    log_warn "No services defined in '${stack_file}'."
    return 0
  fi

  local s_name
  for s_name in "${svc_names[@]}"; do
    "${CONTAINER_ENGINE}" ps -a --filter "name=^${s_name}$" --format "table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}"
  done
}

compose_validate() {
  local stack_file="$1"
  local py_cmd
  py_cmd="$(_compose_python)" || return 1

  local raw_json ordered_json
  raw_json="$(_parse_spindb_stack_json "${stack_file}")" || return 1
  ordered_json="$(_resolve_stack_order_json "${raw_json}")" || return 1

  local count
  count="$(printf '%s' "${ordered_json}" | "${py_cmd}" -c 'import json,sys; print(len(json.load(sys.stdin).get("services",[])))')"
  log_success "Validated ${count} service(s) in '${stack_file}'."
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
      log_error "Unknown compose action '${action}'. Valid: up, down, status, validate."
      return 1
      ;;
  esac
}
