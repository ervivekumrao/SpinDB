#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.

set -e

# Resolve sqlcmd binary location
if [[ -f /opt/mssql-tools/bin/sqlcmd ]]; then
  SQLCMD_BIN="/opt/mssql-tools/bin/sqlcmd"
elif [[ -f /opt/mssql-tools18/bin/sqlcmd ]]; then
  SQLCMD_BIN="/opt/mssql-tools18/bin/sqlcmd -C"
else
  SQLCMD_BIN="sqlcmd -C"
fi

# Literal string substitution safe for passwords containing /, &, \, or quotes.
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

# Asynchronously wait for SQL Server and apply initialization scripts
(
  for _ in $(seq 1 45); do
    if SQLCMDPASSWORD="${MSSQL_SA_PASSWORD}" ${SQLCMD_BIN} -S localhost -U sa -Q "SELECT 1" >/dev/null 2>&1; then
      echo "SQL Server engine is responsive. Executing setupDB.sql..."
      if [[ -f /var/custom/setupDB.sql ]]; then
        tmp_sql="$(mktemp /tmp/spindb-setup.XXXXXX.sql)"
        chmod 0600 "${tmp_sql}"
        cp /var/custom/setupDB.sql "${tmp_sql}"
        [[ -n "${MSSQL_DB}" && "${MSSQL_DB}" != "MSSQL_DB_VALUE" ]] && _replace_literal "${tmp_sql}" "mssqldb" "${MSSQL_DB}"
        [[ -n "${MSSQL_USER}" && "${MSSQL_USER}" != "MSSQL_USER_VALUE" ]] && _replace_literal "${tmp_sql}" "userid" "${MSSQL_USER}"
        if [[ -n "${MSSQL_PASSWORD}" && "${MSSQL_PASSWORD}" != "MSSQL_PASSWORD_VALUE" ]]; then
          _replace_literal "${tmp_sql}" "P@55w0rd" "${MSSQL_PASSWORD}"
          _replace_literal "${tmp_sql}" "userpass" "${MSSQL_PASSWORD}"
        fi
        [[ -n "${MSSQL_SCHEMA}" && "${MSSQL_SCHEMA}" != "MSSQL_SCHEMA_VALUE" ]] && _replace_literal "${tmp_sql}" "userdata" "${MSSQL_SCHEMA}"
        SQLCMDPASSWORD="${MSSQL_SA_PASSWORD}" ${SQLCMD_BIN} -S localhost -U sa -i "${tmp_sql}" || true
        rm -f "${tmp_sql}"
      fi
      echo "SQL Server initialization script applied successfully."
      break
    fi
    sleep 2
  done
) &

exec /opt/mssql/bin/sqlservr
