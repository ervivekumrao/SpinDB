#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
# ==============================================================================
# lib/engine.sh - Platform Detection, Container Engine Runtime & Pre-flight Diagnostics
# ==============================================================================

[[ -n "${_LIB_ENGINE_LOADED:-}" ]] && return 0
_LIB_ENGINE_LOADED=1

detect_os() {
  OS_FAMILY="unknown"
  OS_NAME="Linux"
  OS_VERSION=""
  IS_WSL=false

  if [[ -f /proc/version ]] && grep -qi "microsoft" /proc/version; then
    IS_WSL=true
  fi

  if [[ "$OSTYPE" == "darwin"* ]]; then
    OS_FAMILY="macos"
    OS_VERSION="$(sw_vers -productVersion 2>/dev/null || echo '')"
    OS_NAME="macOS ${OS_VERSION}"
  elif [[ -f /etc/os-release ]]; then
    # shellcheck disable=SC1091
    source /etc/os-release
    OS_NAME="${PRETTY_NAME:-$NAME}"
    OS_VERSION="${VERSION_ID:-}"
    case "${ID,,}" in
      ubuntu|debian|pop|mint|kali|raspbian)
        OS_FAMILY="debian_like"
        ;;
      fedora|rhel|centos|rocky|almalinux)
        OS_FAMILY="rhel_like"
        ;;
      arch|manjaro|endeavouros)
        OS_FAMILY="arch_like"
        ;;
      alpine)
        OS_FAMILY="alpine"
        ;;
      opensuse*|sles)
        OS_FAMILY="suse"
        ;;
      *)
        if [[ "${ID_LIKE,,}" =~ debian ]]; then
          OS_FAMILY="debian_like"
        elif [[ "${ID_LIKE,,}" =~ (rhel|fedora|centos) ]]; then
          OS_FAMILY="rhel_like"
        elif [[ "${ID_LIKE,,}" =~ arch ]]; then
          OS_FAMILY="arch_like"
        else
          OS_FAMILY="linux_generic"
        fi
        ;;
    esac
  fi
}

get_install_command() {
  local package="$1"
  local target_family="${2:-${OS_FAMILY:-unknown}}"
  if [[ "${target_family}" == "unknown" ]]; then
    detect_os
    target_family="${OS_FAMILY}"
  fi

  case "${target_family}" in
    debian_like)
      case "${package}" in
        podman) echo "sudo apt-get update && sudo apt-get install -y podman podman-docker" ;;
        docker) echo "sudo apt-get update && sudo apt-get install -y docker.io docker-buildx" ;;
        *)      echo "sudo apt-get update && sudo apt-get install -y ${package}" ;;
      esac
      ;;
    rhel_like)
      case "${package}" in
        podman) echo "sudo dnf install -y podman" ;;
        docker) echo "sudo dnf install -y docker && sudo systemctl enable --now docker" ;;
        *)      echo "sudo dnf install -y ${package}" ;;
      esac
      ;;
    arch_like)
      case "${package}" in
        podman) echo "sudo pacman -S --noconfirm podman" ;;
        docker) echo "sudo pacman -S --noconfirm docker && sudo systemctl enable --now docker" ;;
        *)      echo "sudo pacman -S --noconfirm ${package}" ;;
      esac
      ;;
    alpine)
      case "${package}" in
        podman) echo "sudo apk add podman" ;;
        docker) echo "sudo apk add docker && sudo rc-update add docker boot && sudo service docker start" ;;
        *)      echo "sudo apk add ${package}" ;;
      esac
      ;;
    macos)
      case "${package}" in
        podman) echo "brew install podman && podman machine init && podman machine start" ;;
        docker) echo "brew install --cask docker" ;;
        *)      echo "brew install ${package}" ;;
      esac
      ;;
    *)
      case "${package}" in
        podman) echo "Install podman via system package manager (e.g. apt, dnf, pacman, brew)" ;;
        docker) echo "Install docker from https://docs.docker.com/engine/install/" ;;
        *)      echo "Install ${package} using your system package manager" ;;
      esac
      ;;
  esac
}

run_preflight_check() {
  detect_os
  local missing_tools=()
  local podman_present=false
  local docker_present=false
  local podman_version=""
  local docker_version=""

  log_header "HOST ENVIRONMENT & PRE-FLIGHT SYSTEM CHECKUP"
  printf "  %bOperating System:%b %s" "${CLR_BOLD}" "${CLR_RESET}" "${OS_NAME}"
  if [[ -n "${OS_VERSION}" && "${OS_NAME}" != *"${OS_VERSION}"* ]]; then
    printf " (%s)" "${OS_VERSION}"
  fi
  if [[ "${IS_WSL}" == "true" ]]; then
    printf " [WSL2 Environment]"
  fi
  printf "\n"
  printf "  %bOS Family / Arch:%b %s (%s)\n" "${CLR_BOLD}" "${CLR_RESET}" "${OS_FAMILY}" "$(uname -m)"
  printf "  %bKernel Release:%b   %s\n" "${CLR_BOLD}" "${CLR_RESET}" "$(uname -r)"

  # Check Shell version
  local bash_version="${BASH_VERSION:-unknown}"
  if [[ "${BASH_VERSINFO[0]:-0}" -ge 4 ]]; then
    printf "  %bShell Version:%b    GNU Bash %s %b[PASS]%b\n" "${CLR_BOLD}" "${CLR_RESET}" "${bash_version}" "${CLR_GREEN}" "${CLR_RESET}"
  else
    printf "  %bShell Version:%b    GNU Bash %s %b[FAIL - Bash >= 4.0 required]%b\n" "${CLR_BOLD}" "${CLR_RESET}" "${bash_version}" "${CLR_RED}" "${CLR_RESET}"
    missing_tools+=("bash")
  fi

  # Check required POSIX utilities
  local required_tools=("awk" "sed" "grep" "cut" "tr" "mktemp" "mkdir" "cp" "chmod" "curl")
  local tool_failures=()

  for tool in "${required_tools[@]}"; do
    if ! command -v "${tool}" >/dev/null 2>&1; then
      tool_failures+=("${tool}")
      missing_tools+=("${tool}")
    fi
  done

  if [[ ${#tool_failures[@]} -eq 0 ]]; then
    printf "  %bCore Utilities:%b   awk, sed, grep, cut, tr, mktemp, curl %b[ALL AVAILABLE]%b\n" "${CLR_BOLD}" "${CLR_RESET}" "${CLR_GREEN}" "${CLR_RESET}"
  else
    printf "  %bCore Utilities:%b   %b[MISSING: %s]%b\n" "${CLR_BOLD}" "${CLR_RESET}" "${CLR_RED}" "${tool_failures[*]}" "${CLR_RESET}"
  fi

  if command -v python3 >/dev/null 2>&1; then
    printf "  %bPython 3:%b         %s %b[AVAILABLE]%b\n" "${CLR_BOLD}" "${CLR_RESET}" "$(python3 --version 2>/dev/null || echo 'available')" "${CLR_GREEN}" "${CLR_RESET}"
  elif command -v python >/dev/null 2>&1; then
    printf "  %bPython:%b           %s %b[AVAILABLE]%b\n" "${CLR_BOLD}" "${CLR_RESET}" "$(python --version 2>/dev/null || echo 'available')" "${CLR_GREEN}" "${CLR_RESET}"
  else
    printf "  %bPython 3:%b         %b[NOT INSTALLED - recommended for catalog, compose, JSON output & Studio]%b\n" "${CLR_BOLD}" "${CLR_RESET}" "${CLR_YELLOW}" "${CLR_RESET}"
  fi

  # Container Engines Checkup
  local podman_operational=false
  local docker_operational=false

  if command -v podman >/dev/null 2>&1; then
    podman_present=true
    podman_version="$(podman --version 2>/dev/null || echo 'available')"
    if podman info >/dev/null 2>&1; then
      podman_operational=true
    fi
  fi

  if command -v docker >/dev/null 2>&1; then
    docker_present=true
    docker_version="$(docker --version 2>/dev/null || echo 'available')"
    if docker info >/dev/null 2>&1; then
      docker_operational=true
    fi
  fi

  printf -- "-------------------------------------------------------------------------------\n"
  printf "  %bContainer Engines:%b\n" "${CLR_BOLD}" "${CLR_RESET}"

  if [[ "${podman_present}" == "true" ]]; then
    if [[ "${podman_operational}" == "true" ]]; then
      printf "    * Podman (Primary):  %b%s [ACTIVE]%b\n" "${CLR_GREEN}" "${podman_version}" "${CLR_RESET}"
    else
      printf "    * Podman (Primary):  %b%s [NON-OPERATIONAL: Rootless subuid/subgid or socket unavailable]%b\n" "${CLR_YELLOW}" "${podman_version}" "${CLR_RESET}"
    fi
  else
    printf "    * Podman (Primary):  %bNOT INSTALLED (Recommended for rootless execution)%b\n" "${CLR_YELLOW}" "${CLR_RESET}"
  fi

  if [[ "${docker_present}" == "true" ]]; then
    if [[ "${docker_operational}" == "true" ]]; then
      local docker_state="[STANDBY]"
      if [[ "${podman_operational}" != "true" ]]; then
        docker_state="[ACTIVE AS PRIMARY/FALLBACK]"
      fi
      printf "    * Docker (Engine):   %b%s %s%b\n" "${CLR_GREEN}" "${docker_version}" "${docker_state}" "${CLR_RESET}"
    else
      printf "    * Docker (Engine):   %b%s [INSTALLED BUT DAEMON NOT RESPONDING]%b\n" "${CLR_YELLOW}" "${docker_version}" "${CLR_RESET}"
    fi
  else
    printf "    * Docker (Fallback): %bNOT INSTALLED%b\n" "${CLR_YELLOW}" "${CLR_RESET}"
  fi

  printf "%b===============================================================================%b\n" "${CLR_BOLD}${CLR_CYAN}" "${CLR_RESET}"

  # Report missing core tools
  if [[ ${#missing_tools[@]} -gt 0 ]]; then
    log_error "Required system utilities are missing on your host!"
    printf "Please install them by executing:\n\n"
    for tool in "${missing_tools[@]}"; do
      printf "  %b%s%b\n" "${CLR_BOLD}" "$(get_install_command "${tool}")" "${CLR_RESET}"
    done
    printf "\n"
    exit 1
  fi

  # Determine active container engine
  if [[ -n "${CONTAINER_ENGINE}" ]]; then
    CONTAINER_ENGINE="${CONTAINER_ENGINE,,}"
    if [[ "${CONTAINER_ENGINE}" != "podman" && "${CONTAINER_ENGINE}" != "docker" ]]; then
      log_error "Unsupported container engine '${CONTAINER_ENGINE}'. Allowed values: podman, docker."
      exit 1
    fi
    if ! command -v "${CONTAINER_ENGINE}" >/dev/null 2>&1; then
      log_error "Explicitly requested engine '${CONTAINER_ENGINE}' is not installed!"
      printf "Run this command to install it for your %s system:\n\n" "${OS_NAME}"
      printf "  %b%s%b\n\n" "${CLR_BOLD}${CLR_GREEN}" "$(get_install_command "${CONTAINER_ENGINE}")" "${CLR_RESET}"
      exit 1
    elif ! "${CONTAINER_ENGINE}" info >/dev/null 2>&1; then
      log_error "Engine '${CONTAINER_ENGINE}' is installed on PATH but its runtime daemon or namespace is not operational!"
      exit 1
    fi
  elif [[ "${podman_operational}" == "true" ]]; then
    CONTAINER_ENGINE="podman"
  elif [[ "${docker_operational}" == "true" ]]; then
    CONTAINER_ENGINE="docker"
    if [[ "${podman_present}" == "true" ]]; then
      printf "\n"
      printf "%b+-----------------------------------------------------------------------------+%b\n" "${CLR_BOLD}${CLR_YELLOW}" "${CLR_RESET}"
      printf "%b| [NOTICE] Podman is installed but its rootless namespace/socket is inactive. |%b\n" "${CLR_BOLD}${CLR_YELLOW}" "${CLR_RESET}"
      printf "%b| Automatically utilizing operational Docker runtime.                         |%b\n" "${CLR_BOLD}${CLR_YELLOW}" "${CLR_RESET}"
      printf "%b+-----------------------------------------------------------------------------+%b\n" "${CLR_BOLD}${CLR_YELLOW}" "${CLR_RESET}"
    else
      printf "\n"
      printf "%b+-----------------------------------------------------------------------------+%b\n" "${CLR_BOLD}${CLR_YELLOW}" "${CLR_RESET}"
      printf "%b| [WARNING] Podman is not installed on this system.                           |%b\n" "${CLR_BOLD}${CLR_YELLOW}" "${CLR_RESET}"
      printf "%b| Falling back to Docker engine.                                              |%b\n" "${CLR_BOLD}${CLR_YELLOW}" "${CLR_RESET}"
      printf "%b| For enhanced security (rootless, daemonless), migrating to Podman is advised.|%b\n" "${CLR_BOLD}${CLR_YELLOW}" "${CLR_RESET}"
      printf "%b+-----------------------------------------------------------------------------+%b\n" "${CLR_BOLD}${CLR_YELLOW}" "${CLR_RESET}"
      printf "To install Podman on your %s host, simply run:\n\n" "${OS_NAME}"
      printf "  %b%s%b\n\n" "${CLR_BOLD}${CLR_GREEN}" "$(get_install_command 'podman')" "${CLR_RESET}"
    fi
  else
    printf "\n"
    printf "%b+-----------------------------------------------------------------------------+%b\n" "${CLR_BOLD}${CLR_RED}" "${CLR_RESET}"
    printf "%b| [ERROR] No operational container engine found on your host!                 |%b\n" "${CLR_BOLD}${CLR_RED}" "${CLR_RESET}"
    printf "%b| Neither Podman nor Docker is running or accessible without root.            |%b\n" "${CLR_BOLD}${CLR_RED}" "${CLR_RESET}"
    printf "%b+-----------------------------------------------------------------------------+%b\n" "${CLR_BOLD}${CLR_RED}" "${CLR_RESET}"
    printf "Please ensure Docker service is started or install Podman on %s:\n\n" "${OS_NAME}"
    printf "  %b%s%b\n\n" "${CLR_BOLD}${CLR_GREEN}" "$(get_install_command 'podman')" "${CLR_RESET}"
    printf "Alternative: Install/start Docker:\n"
    printf "  %b%s%b\n\n" "${CLR_BOLD}" "$(get_install_command 'docker')" "${CLR_RESET}"
    exit 1
  fi

  if [[ "${PREFLIGHT_ONLY:-false}" == "true" ]]; then
    log_success "Pre-flight check complete. System is ready to run containers with '${CONTAINER_ENGINE}'."
    exit 0
  fi
}
