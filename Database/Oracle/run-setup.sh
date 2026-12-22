#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
set -e

_replace_literal() {
  local file="$1"
  local needle="$2"
  local value="$3"
  awk -v n="${needle}" -v v="${value}" '
    {
      out = ""
      rest = $0
      while ((idx = index(rest, n)) > 0) {
        out = out substr(rest, 1, idx - 1) v
        rest = substr(rest, idx + length(n))
      }
      print out rest
    }
  ' "${file}" > "${file}.tmp" && mv -f "${file}.tmp" "${file}"
}

if [[ -f /u01/scripts/setupDB.sql ]]; then
  tmp_sql="$(mktemp /tmp/spindb-ora.XXXXXX.sql)"
  chmod 0600 "${tmp_sql}"
  cp /u01/scripts/setupDB.sql "${tmp_sql}"
  [[ -n "${USER_NAME:-}" && "${USER_NAME}" != "USER_NAME_VALUE" ]] && _replace_literal "${tmp_sql}" "userid" "${USER_NAME}"
  [[ -n "${USER_PASSWORD:-}" && "${USER_PASSWORD}" != "USER_PASSWORD_VALUE" ]] && _replace_literal "${tmp_sql}" "0raclePa55w0rd" "${USER_PASSWORD}"
  # Pass credentials via stdin to avoid exposing ADMIN_PASSWORD in process argv.
  printf 'CONNECT admin/"%s"@localhost:1521/%s\n@%s\nEXIT;\n' "${ADMIN_PASSWORD}" "${DATABASE_NAME}" "${tmp_sql}" | sqlplus -s /nolog
  rm -f "${tmp_sql}"
fi
