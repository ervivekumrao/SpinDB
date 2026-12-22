#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
# ==============================================================================
# lib/logger.sh - Standardized Logging & Formatting Subsystem
# ==============================================================================

# Guard against multiple inclusion
[[ -n "${_LIB_LOGGER_LOADED:-}" ]] && return 0
_LIB_LOGGER_LOADED=1

if [[ -z "${NO_COLOR:-}" && -t 1 && "${TERM:-dumb}" != "dumb" ]]; then
  CLR_RESET="\033[0m"
  CLR_BOLD="\033[1m"
  CLR_RED="\033[31m"
  CLR_GREEN="\033[32m"
  CLR_YELLOW="\033[33m"
  CLR_BLUE="\033[34m"
  CLR_CYAN="\033[36m"
  # shellcheck disable=SC2034
  CLR_GRAY="\033[90m"
else
  CLR_RESET=""
  CLR_BOLD=""
  CLR_RED=""
  CLR_GREEN=""
  CLR_YELLOW=""
  CLR_BLUE=""
  CLR_CYAN=""
  # shellcheck disable=SC2034
  CLR_GRAY=""
fi

log_info() {
  printf "%b==>%b %s\n" "${CLR_BOLD}${CLR_BLUE}" "${CLR_RESET}" "$*"
}

log_success() {
  printf "%b[SUCCESS]%b %s\n" "${CLR_BOLD}${CLR_GREEN}" "${CLR_RESET}" "$*"
}

log_warn() {
  printf "%b[WARNING]%b %s\n" "${CLR_BOLD}${CLR_YELLOW}" "${CLR_RESET}" "$*" >&2
}

log_error() {
  printf "%b[ERROR]%b %s\n" "${CLR_BOLD}${CLR_RED}" "${CLR_RESET}" "$*" >&2
}

log_header() {
  printf "\n%b===============================================================================%b\n" "${CLR_BOLD}${CLR_CYAN}" "${CLR_RESET}"
  printf "%b  %s%b\n" "${CLR_BOLD}${CLR_CYAN}" "$*" "${CLR_RESET}"
  printf "%b===============================================================================%b\n" "${CLR_BOLD}${CLR_CYAN}" "${CLR_RESET}"
}
