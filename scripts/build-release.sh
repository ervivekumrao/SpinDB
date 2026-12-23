#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
# ==============================================================================
# scripts/build-release.sh - Build versioned SpinDB release archive + SHA-256
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
VERSION="${1:-1.0.0}"
OUT_DIR="${2:-${PROJECT_ROOT}/dist}"

if [[ ! "${VERSION}" =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "ERROR: Invalid release version '${VERSION}'." >&2
  exit 1
fi

mkdir -p "${OUT_DIR}"
ARCHIVE_NAME="spindb-${VERSION}.tar.gz"
ARCHIVE_PATH="${OUT_DIR}/${ARCHIVE_NAME}"
CHECKSUM_PATH="${ARCHIVE_PATH}.sha256"

tar -czf "${ARCHIVE_PATH}" \
  -C "${PROJECT_ROOT}" \
  --exclude=".git" \
  --exclude="dist" \
  --exclude="tmp" \
  --exclude="__pycache__" \
  --exclude="*.pyc" \
  bin lib config studio Database Formula scripts tests docs Makefile LICENSE README.md

if command -v sha256sum >/dev/null 2>&1; then
  (cd "${OUT_DIR}" && sha256sum "${ARCHIVE_NAME}" > "$(basename "${CHECKSUM_PATH}")")
elif command -v shasum >/dev/null 2>&1; then
  (cd "${OUT_DIR}" && shasum -a 256 "${ARCHIVE_NAME}" > "$(basename "${CHECKSUM_PATH}")")
else
  echo "ERROR: Neither sha256sum nor shasum found." >&2
  exit 1
fi

echo "Release artifact created: ${ARCHIVE_PATH}"
echo "SHA-256 checksum created: ${CHECKSUM_PATH}"
