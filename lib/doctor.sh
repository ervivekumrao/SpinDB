#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
# ==============================================================================
# lib/doctor.sh - Environment Diagnostics & Shell Completion Generator
# ==============================================================================

[[ -n "${_LIB_DOCTOR_LOADED:-}" ]] && return 0
_LIB_DOCTOR_LOADED=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${SCRIPT_DIR}/.." && pwd)}"

# shellcheck source=lib/logger.sh
source "${PROJECT_ROOT}/lib/logger.sh"
# shellcheck source=lib/engine.sh
source "${PROJECT_ROOT}/lib/engine.sh"
# shellcheck source=lib/port.sh
source "${PROJECT_ROOT}/lib/port.sh"

_doctor_check_line() {
  local level="$1"
  local label="$2"
  local detail="$3"
  case "${level}" in
    PASS) printf "  %b[PASS]%b %-28s %s\n" "${CLR_GREEN}" "${CLR_RESET}" "${label}" "${detail}" ;;
    WARN) printf "  %b[WARN]%b %-28s %s\n" "${CLR_YELLOW}" "${CLR_RESET}" "${label}" "${detail}" ;;
    FAIL) printf "  %b[FAIL]%b %-28s %s\n" "${CLR_RED}" "${CLR_RESET}" "${label}" "${detail}" ;;
    *)    printf "  [INFO] %-28s %s\n" "${label}" "${detail}" ;;
  esac
}

run_doctor() {
  detect_os
  local warnings=0
  local failures=0

  log_header "SPINDB DOCTOR - ENVIRONMENT & READINESS DIAGNOSTICS"
  _doctor_check_line "INFO" "Host OS" "${OS_NAME} (${OS_FAMILY}, $(uname -m))$([[ "${IS_WSL}" == "true" ]] && echo ' [WSL2]')"

  # Bash >= 4.0
  if [[ "${BASH_VERSINFO[0]:-0}" -ge 4 ]]; then
    _doctor_check_line "PASS" "GNU Bash" "${BASH_VERSION}"
  else
    _doctor_check_line "FAIL" "GNU Bash" "${BASH_VERSION} (requires >= 4.0)"
    failures=$((failures + 1))
  fi

  # Core tools
  local tool missing=()
  for tool in awk sed grep cut tr mktemp curl; do
    command -v "${tool}" >/dev/null 2>&1 || missing+=("${tool}")
  done
  if [[ ${#missing[@]} -eq 0 ]]; then
    _doctor_check_line "PASS" "Core POSIX Utilities" "awk, sed, grep, cut, tr, mktemp, curl"
  else
    _doctor_check_line "FAIL" "Core POSIX Utilities" "Missing: ${missing[*]}"
    failures=$((failures + 1))
  fi

  # Python 3
  if command -v python3 >/dev/null 2>&1; then
    _doctor_check_line "PASS" "Python 3" "$(python3 --version 2>/dev/null)"
  else
    _doctor_check_line "WARN" "Python 3" "Not installed (needed for catalog cache, compose, JSON output & Web Studio)"
    warnings=$((warnings + 1))
  fi

  # Container runtimes
  local any_runtime=false
  if command -v podman >/dev/null 2>&1; then
    if podman info >/dev/null 2>&1; then
      any_runtime=true
      _doctor_check_line "PASS" "Podman Runtime" "$(podman --version 2>/dev/null)"
    else
      _doctor_check_line "WARN" "Podman Runtime" "Installed but daemon/rootless socket inactive"
      warnings=$((warnings + 1))
    fi
  else
    _doctor_check_line "INFO" "Podman Runtime" "Not installed"
  fi

  if command -v docker >/dev/null 2>&1; then
    if docker info >/dev/null 2>&1; then
      any_runtime=true
      _doctor_check_line "PASS" "Docker Runtime" "$(docker --version 2>/dev/null)"
    else
      _doctor_check_line "WARN" "Docker Runtime" "Installed but daemon unreachable"
      warnings=$((warnings + 1))
    fi
  else
    _doctor_check_line "INFO" "Docker Runtime" "Not installed"
  fi

  if [[ "${any_runtime}" != "true" ]]; then
    _doctor_check_line "FAIL" "Container Runtime" "Neither Podman nor Docker is operational"
    failures=$((failures + 1))
  fi

  # Linux-specific rootless & cgroups checks
  if [[ "${OS_FAMILY}" != "macos" ]]; then
    local user_name="${USER:-$(id -un 2>/dev/null || echo '')}"
    if [[ -f /etc/subuid && -n "${user_name}" ]]; then
      if grep -q "^${user_name}:" /etc/subuid 2>/dev/null; then
        _doctor_check_line "PASS" "Rootless subuid" "Configured for '${user_name}'"
      else
        _doctor_check_line "WARN" "Rootless subuid" "No entry for '${user_name}' in /etc/subuid (rootless Podman may fail)"
        warnings=$((warnings + 1))
      fi
    fi

    if [[ -f /sys/fs/cgroup/cgroup.controllers ]]; then
      _doctor_check_line "PASS" "cgroups v2" "Active"
    else
      _doctor_check_line "WARN" "cgroups v2" "Not detected (resource limits may be restricted in rootless mode)"
      warnings=$((warnings + 1))
    fi

    if command -v getenforce >/dev/null 2>&1; then
      local se_mode
      se_mode="$(getenforce 2>/dev/null || echo 'Unknown')"
      _doctor_check_line "INFO" "SELinux Mode" "${se_mode} (:Z applied automatically only on native Podman)"
    fi
  fi

  # Snapshot directory check
  local snap_dir="${SPINDB_SNAPSHOT_DIR:-${XDG_DATA_HOME:-${HOME:-/tmp}/.local/share}/spindb/snapshots}"
  if [[ -d "${snap_dir}" ]]; then
    local perms
    perms="$(stat -c '%a' "${snap_dir}" 2>/dev/null || stat -f '%Lp' "${snap_dir}" 2>/dev/null || echo 'unknown')"
    if [[ "${perms}" == "700" || "${perms}" == "unknown" ]]; then
      _doctor_check_line "PASS" "Snapshot Directory" "${snap_dir} (mode ${perms})"
    else
      _doctor_check_line "WARN" "Snapshot Directory" "${snap_dir} has mode ${perms} (recommended: 700)"
      warnings=$((warnings + 1))
    fi
  else
    _doctor_check_line "INFO" "Snapshot Directory" "${snap_dir} (will be created with mode 0700 on first snapshot)"
  fi

  # Common default ports quick check (host TCP sockets only, fast)
  local busy_ports=()
  local check_ports=(3306 5432 6379 1433 1521 8123 27017 26257 8080 8088 10000 50000)
  local p
  for p in "${check_ports[@]}"; do
    if timeout 1 bash -c "</dev/tcp/127.0.0.1/${p}" 2>/dev/null; then
      busy_ports+=("${p}")
    fi
  done
  if [[ ${#busy_ports[@]} -eq 0 ]]; then
    _doctor_check_line "PASS" "Default DB Ports" "All checked default ports are free on 127.0.0.1"
  else
    _doctor_check_line "INFO" "Default DB Ports" "Currently in use on 127.0.0.1: ${busy_ports[*]} (auto-allocation will skip them)"
  fi

  printf -- "-------------------------------------------------------------------------------\n"
  printf "  Summary: %d failure(s), %d warning(s)\n\n" "${failures}" "${warnings}"
  if [[ ${failures} -gt 0 ]]; then
    return 1
  fi
  return 0
}

print_shell_completions() {
  local shell_name="${1:-bash}"
  local engines="mysql mariadb postgres pgvector postgis timescaledb mssql oracle mongodb db2 redis clickhouse cockroach snowflake duckdb databricks"
  local subcmds="status start restart stop logs rm remove prune connect cli env seed snapshot up down compose versions studio ui doctor completions"

  case "${shell_name,,}" in
    bash)
      cat <<EOF
# Bash completion for spinctl (add: eval "\$(spinctl completions bash)")
_spinctl_completions() {
  local cur prev opts subcmds engines
  COMPREPLY=()
  cur="\${COMP_WORDS[COMP_CWORD]}"
  prev="\${COMP_WORDS[COMP_CWORD-1]}"
  subcmds="${subcmds}"
  engines="${engines}"
  opts="-t --database-type -v --database-version -n --database-name -p --port -b --bind --bind-all -e --engine -d --data-dir -m --memory --cpus --ttl --seed --init-dir --network --project --env -f --force --rebuild --random-password --no-healthcheck -c --preflight -h --help"

  case "\${prev}" in
    -t|--database-type|versions)
      COMPREPLY=( \$(compgen -W "\${engines}" -- "\${cur}") )
      return 0
      ;;
    -e|--engine)
      COMPREPLY=( \$(compgen -W "podman docker" -- "\${cur}") )
      return 0
      ;;
    completions)
      COMPREPLY=( \$(compgen -W "bash zsh fish" -- "\${cur}") )
      return 0
      ;;
    snapshot)
      COMPREPLY=( \$(compgen -W "create restore list rm" -- "\${cur}") )
      return 0
      ;;
  esac

  if [[ "\${COMP_CWORD}" -eq 1 ]]; then
    COMPREPLY=( \$(compgen -W "\${subcmds} \${opts}" -- "\${cur}") )
  else
    COMPREPLY=( \$(compgen -W "\${opts}" -- "\${cur}") )
  fi
}
complete -F _spinctl_completions spinctl
EOF
      ;;
    zsh)
      cat <<EOF
#compdef spinctl
# Zsh completion for spinctl (add: eval "\$(spinctl completions zsh)")
_spinctl() {
  local -a subcmds engines flags
  subcmds=(${subcmds})
  engines=(${engines})
  flags=(
    '-t[Database engine]:engine:(\${engines})'
    '--database-type[Database engine]:engine:(\${engines})'
    '-v[Version tag]:version:'
    '-n[Container name]:name:'
    '-p[Host port]:port:'
    '-e[Container runtime]:runtime:(podman docker)'
    '--engine[Container runtime]:runtime:(podman docker)'
    '--random-password[Generate ephemeral password]'
    '--bind-all[Bind to 0.0.0.0]'
    '-f[Force recreate]'
    '--force[Force recreate]'
    '--rebuild[Build local Dockerfile]'
    '--no-healthcheck[Disable OCI healthcheck]'
    '-c[Run preflight check]'
    '-h[Show help]'
    '--help[Show help]'
  )
  if (( CURRENT == 2 )); then
    _describe 'subcommand' subcmds
  fi
  _arguments \$flags
}
compdef _spinctl spinctl
EOF
      ;;
    fish)
      cat <<EOF
# Fish completion for spinctl (add: spinctl completions fish | source)
complete -c spinctl -f
complete -c spinctl -n "__fish_use_subcommand" -a "${subcmds}"
complete -c spinctl -s t -l database-type -xa "${engines}"
complete -c spinctl -s e -l engine -xa "podman docker"
complete -c spinctl -n "__fish_seen_subcommand_from completions" -xa "bash zsh fish"
complete -c spinctl -n "__fish_seen_subcommand_from snapshot" -xa "create restore list rm"
complete -c spinctl -l random-password -d "Generate ephemeral random password"
complete -c spinctl -l bind-all -d "Bind to 0.0.0.0"
complete -c spinctl -s f -l force -d "Force recreate container"
complete -c spinctl -l rebuild -d "Build local Dockerfile"
complete -c spinctl -l no-healthcheck -d "Disable OCI healthcheck"
complete -c spinctl -s h -l help -d "Show help"
EOF
      ;;
    *)
      log_error "Unsupported shell '${shell_name}'. Supported: bash, zsh, fish."
      return 1
      ;;
  esac
}
