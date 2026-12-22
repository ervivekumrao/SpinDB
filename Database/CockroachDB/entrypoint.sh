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

# Run background setup once the node is accepting SQL queries
(
  for _ in $(seq 1 30); do
    if /cockroach/cockroach sql --insecure -e "SELECT 1;" >/dev/null 2>&1; then
      if [[ -f /setupDB.sql ]]; then
        tmp_sql="$(mktemp /tmp/spindb-crdb.XXXXXX.sql)"
        chmod 0600 "${tmp_sql}"
        cp /setupDB.sql "${tmp_sql}"
        [[ -n "${COCKROACH_DATABASE}" && "${COCKROACH_DATABASE}" != "COCKROACH_DATABASE_VALUE" ]] && _replace_literal "${tmp_sql}" "userdata" "${COCKROACH_DATABASE}"
        [[ -n "${COCKROACH_USER}" && "${COCKROACH_USER}" != "COCKROACH_USER_VALUE" ]] && _replace_literal "${tmp_sql}" "userid" "${COCKROACH_USER}"
        if [[ -n "${COCKROACH_PASSWORD}" && "${COCKROACH_PASSWORD}" != "COCKROACH_PASSWORD_VALUE" ]]; then
          _replace_literal "${tmp_sql}" "P@55w0rd" "${COCKROACH_PASSWORD}"
          _replace_literal "${tmp_sql}" "userPassword" "${COCKROACH_PASSWORD}"
        fi
        /cockroach/cockroach sql --insecure < "${tmp_sql}" || true
        rm -f "${tmp_sql}"
      fi
      echo "CockroachDB initial database setup completed."
      break
    fi
    sleep 2
  done
) &

exec /cockroach/cockroach start-single-node --insecure --http-addr=0.0.0.0:8080 --listen-addr=0.0.0.0:26257 "$@"
