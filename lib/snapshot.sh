#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
# ==============================================================================
# lib/snapshot.sh - Database Snapshot, Backup & Restore Subsystem
# ==============================================================================

[[ -n "${_LIB_SNAPSHOT_LOADED:-}" ]] && return 0
_LIB_SNAPSHOT_LOADED=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${SCRIPT_DIR}/.." && pwd)}"

# shellcheck source=lib/logger.sh
source "${PROJECT_ROOT}/lib/logger.sh"
# shellcheck source=lib/port.sh
source "${PROJECT_ROOT}/lib/port.sh"

get_snapshot_dir() {
  local sdir="${SPINDB_SNAPSHOT_DIR:-}"
  if [[ -z "${sdir}" ]]; then
    if [[ -n "${XDG_DATA_HOME:-}" ]]; then
      sdir="${XDG_DATA_HOME}/spindb/snapshots"
    elif [[ -n "${HOME:-}" ]]; then
      sdir="${HOME}/.local/share/spindb/snapshots"
    else
      sdir="/tmp/spindb-snapshots-${UID:-1000}"
    fi
  fi
  (umask 077 && mkdir -p "${sdir}") 2>/dev/null || true
  chmod 0700 "${sdir}" 2>/dev/null || true
  echo "${sdir}"
}

_sanitize_snapshot_name() {
  local raw="$1"
  echo "${raw//[^a-zA-Z0-9._-]/_}"
}

_snapshot_sha256() {
  local file="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "${file}" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "${file}" | awk '{print $1}'
  fi
}

_snapshot_container_env() {
  local container="$1"
  local pattern="$2"
  local default_val="$3"
  local val
  val="$("${CONTAINER_ENGINE}" inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "${container}" 2>/dev/null | grep -E "^(${pattern})=" | head -n 1 | cut -d= -f2- || true)"
  echo "${val:-${default_val}}"
}

snapshot_create() {
  local container="$1"
  local snap_name="${2:-}"
  local compress="${3:-false}"
  local encrypt="${4:-false}"
  local s3_uri="${5:-}"

  if [[ -z "${container}" ]]; then
    log_error "Container name required. Usage: spinctl snapshot create <container> [snapshot-name] [--compress] [--encrypt] [--s3-uri URI]"
    return 1
  fi

  if [[ "${encrypt}" == "true" ]]; then
    if ! command -v openssl >/dev/null 2>&1; then
      log_error "openssl is required for --encrypt snapshots."
      return 1
    fi
    if [[ -z "${SPINDB_SNAPSHOT_KEY:-}" ]]; then
      log_error "Set SPINDB_SNAPSHOT_KEY environment variable when using --encrypt."
      return 1
    fi
  fi
  if [[ "${compress}" == "true" ]] && ! command -v gzip >/dev/null 2>&1; then
    log_error "gzip is required for --compress snapshots."
    return 1
  fi

  if ! "${CONTAINER_ENGINE}" inspect "${container}" >/dev/null 2>&1; then
    log_error "Container '${container}' not found."
    return 1
  fi

  local engine
  engine="$("${CONTAINER_ENGINE}" inspect -f '{{index .Config.Labels "spindb.engine"}}' "${container}" 2>/dev/null || echo "")"
  engine="$(normalize_engine_name "${engine:-postgres}")"

  if [[ -z "${snap_name}" ]]; then
    snap_name="${container}-$(date +%Y%m%d-%H%M%S)"
  fi
  snap_name="$(_sanitize_snapshot_name "${snap_name}")"

  local sdir
  sdir="$(get_snapshot_dir)"
  local payload_file="${sdir}/${snap_name}.dat"
  local payload_tmp="${payload_file}.tmp"
  local meta_file="${sdir}/${snap_name}.meta"
  local format="sql"
  rm -f "${payload_tmp}"

  # Ensure snapshot artifacts are created owner-readable/writable only (0600).
  local prev_umask
  prev_umask="$(umask)"
  umask 077

  log_info "Creating snapshot '${snap_name}' for '${container}' (${engine})..."

  local create_rc=0
  case "${engine}" in
    postgres|pgvector|postgis|timescaledb)
      local user pass db
      user="$(_snapshot_container_env "${container}" "POSTGRES_USER" "userid")"
      pass="$(_snapshot_container_env "${container}" "POSTGRES_PASSWORD" "P@55w0rd")"
      db="$(_snapshot_container_env "${container}" "POSTGRES_DB" "pgdb")"
      "${CONTAINER_ENGINE}" exec -e PGPASSWORD="${pass}" "${container}" pg_dump -U "${user}" -d "${db}" --clean --if-exists > "${payload_tmp}" || create_rc=$?
      format="sql"
      ;;
    mysql|mariadb)
      local user pass db
      user="$(_snapshot_container_env "${container}" "MYSQL_USER|MARIADB_USER" "userid")"
      pass="$(_snapshot_container_env "${container}" "MYSQL_ROOT_PASSWORD|MARIADB_ROOT_PASSWORD|MYSQL_PASSWORD|MARIADB_PASSWORD" "P@55w0rd")"
      db="$(_snapshot_container_env "${container}" "MYSQL_DATABASE|MARIADB_DATABASE" "userdata")"
      local dump_bin="mysqldump"
      if [[ "${engine}" == "mariadb" ]]; then
        dump_bin="mariadb-dump"
      fi
      # shellcheck disable=SC2016
      "${CONTAINER_ENGINE}" exec -e MYSQL_PWD="${pass}" "${container}" sh -c 'if command -v "$1" >/dev/null 2>&1; then "$1" --single-transaction --routines --triggers -u root "$3"; else mysqldump --single-transaction --routines --triggers -u "$2" "$3"; fi' _ "${dump_bin}" "${user}" "${db}" > "${payload_tmp}" || create_rc=$?
      format="sql"
      ;;
    redis|valkey)
      local pass before_save after_save attempt cli_bin="redis-cli"
      if [[ "${engine}" == "valkey" ]]; then
        cli_bin="valkey-cli"
      fi
      pass="$(_snapshot_container_env "${container}" "REDIS_PASSWORD|VALKEY_PASSWORD" "")"
      local redis_env=()
      if [[ -n "${pass}" && "${pass}" != "REDIS_PASSWORD_VALUE" ]]; then
        redis_env=("-e" "REDISCLI_AUTH=${pass}")
      fi
      before_save="$("${CONTAINER_ENGINE}" exec "${redis_env[@]}" "${container}" "${cli_bin}" LASTSAVE 2>/dev/null | tr -d '\r\n' || echo "0")"
      "${CONTAINER_ENGINE}" exec "${redis_env[@]}" "${container}" "${cli_bin}" BGSAVE >/dev/null || create_rc=$?
      if [[ ${create_rc} -eq 0 ]]; then
        local save_done=false
        for (( attempt=1; attempt<=30; attempt++ )); do
          after_save="$("${CONTAINER_ENGINE}" exec "${redis_env[@]}" "${container}" "${cli_bin}" LASTSAVE 2>/dev/null | tr -d '\r\n' || echo "${before_save}")"
          if [[ -n "${after_save}" && "${after_save}" != "${before_save}" ]]; then
            save_done=true
            break
          fi
          sleep 1
        done
        if [[ "${save_done}" != "true" ]]; then
          log_warn "Redis BGSAVE did not report completion within 30s; copying current dump.rdb."
        fi
        "${CONTAINER_ENGINE}" cp "${container}:/data/dump.rdb" "${payload_tmp}" || create_rc=$?
      fi
      format="rdb"
      ;;
    mongodb)
      local user pass db
      user="$(_snapshot_container_env "${container}" "MONGO_INITDB_ROOT_USERNAME" "userid")"
      pass="$(_snapshot_container_env "${container}" "MONGO_INITDB_ROOT_PASSWORD" "P@55w0rd")"
      db="$(_snapshot_container_env "${container}" "MONGO_INITDB_DATABASE" "mgdb")"
      # shellcheck disable=SC2016
      "${CONTAINER_ENGINE}" exec -e MONGO_SNAP_USER="${user}" -e MONGO_SNAP_PASS="${pass}" -e MONGO_SNAP_DB="${db}" "${container}" sh -c 'exec mongodump -u "$MONGO_SNAP_USER" -p "$MONGO_SNAP_PASS" --authenticationDatabase admin -d "$MONGO_SNAP_DB" --archive' > "${payload_tmp}" || create_rc=$?
      format="mongo-archive"
      ;;
    cockroach)
      local db
      db="$(_snapshot_container_env "${container}" "COCKROACH_DATABASE" "userdata")"
      log_warn "Note: 'cockroach dump' is deprecated/removed in newer CockroachDB versions; consider pg_dump or SQL EXPORT if this fails."
      "${CONTAINER_ENGINE}" exec "${container}" /cockroach/cockroach dump "${db}" --insecure > "${payload_tmp}" || create_rc=$?
      format="sql"
      ;;
    *)
      umask "${prev_umask}"
      log_error "Snapshot creation is not supported for engine '${engine}'."
      rm -f "${payload_tmp}"
      return 1
      ;;
  esac

  if [[ ${create_rc} -ne 0 ]]; then
    umask "${prev_umask}"
    log_error "Snapshot '${snap_name}' failed while exporting data (exit ${create_rc})."
    rm -f "${payload_tmp}"
    return "${create_rc}"
  fi

  if [[ ! -s "${payload_tmp}" ]]; then
    umask "${prev_umask}"
    log_error "Snapshot '${snap_name}' produced an empty payload."
    rm -f "${payload_tmp}"
    return 1
  fi

  # Optional gzip compression and AES-256-CBC (PBKDF2) encryption.
  local compressed_flag="false"
  local encrypted_flag="false"
  if [[ "${compress}" == "true" ]]; then
    gzip -c "${payload_tmp}" > "${payload_tmp}.gz" || {
      umask "${prev_umask}"
      rm -f "${payload_tmp}" "${payload_tmp}.gz"
      log_error "Snapshot compression failed."
      return 1
    }
    mv -f "${payload_tmp}.gz" "${payload_tmp}"
    compressed_flag="true"
  fi
  if [[ "${encrypt}" == "true" ]]; then
    openssl enc -aes-256-cbc -pbkdf2 -salt -pass env:SPINDB_SNAPSHOT_KEY -in "${payload_tmp}" -out "${payload_tmp}.enc" || {
      umask "${prev_umask}"
      rm -f "${payload_tmp}" "${payload_tmp}.enc"
      log_error "Snapshot encryption failed."
      return 1
    }
    mv -f "${payload_tmp}.enc" "${payload_tmp}"
    encrypted_flag="true"
  fi

  chmod 0600 "${payload_tmp}" 2>/dev/null || true
  mv -f "${payload_tmp}" "${payload_file}"
  local checksum
  checksum="$(_snapshot_sha256 "${payload_file}")"

  local meta_tmp="${meta_file}.tmp"
  {
    echo "SCHEMA_VERSION=2"
    echo "SNAPSHOT_NAME=${snap_name}"
    echo "CONTAINER=${container}"
    echo "ENGINE=${engine}"
    echo "FORMAT=${format}"
    echo "COMPRESSED=${compressed_flag}"
    echo "ENCRYPTED=${encrypted_flag}"
    echo "CHECKSUM_SHA256=${checksum}"
    echo "CREATED_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  } > "${meta_tmp}"
  chmod 0600 "${meta_tmp}" 2>/dev/null || true
  mv -f "${meta_tmp}" "${meta_file}"
  umask "${prev_umask}"

  if [[ -n "${s3_uri}" ]]; then
    if ! command -v aws >/dev/null 2>&1; then
      log_error "aws CLI is required for --s3-uri uploads (snapshot kept locally at ${payload_file})."
      return 1
    fi
    aws s3 cp "${payload_file}" "${s3_uri%/}/${snap_name}.dat" || return 1
    aws s3 cp "${meta_file}" "${s3_uri%/}/${snap_name}.meta" || return 1
    log_success "Uploaded snapshot '${snap_name}' to ${s3_uri%/}/"
  fi

  log_success "Snapshot '${snap_name}' saved (${payload_file})."
}

snapshot_restore() {
  local container="$1"
  local snap_name="$2"

  if [[ -z "${container}" || -z "${snap_name}" ]]; then
    log_error "Container and snapshot name required. Usage: spinctl snapshot restore <container> <snapshot-name>"
    return 1
  fi

  snap_name="$(_sanitize_snapshot_name "${snap_name}")"
  local sdir
  sdir="$(get_snapshot_dir)"
  local payload_file="${sdir}/${snap_name}.dat"
  local meta_file="${sdir}/${snap_name}.meta"

  if [[ ! -f "${payload_file}" || ! -f "${meta_file}" ]]; then
    log_error "Snapshot '${snap_name}' not found in ${sdir}."
    return 1
  fi

  local expected_checksum
  expected_checksum="$(awk -F '=' '$1=="CHECKSUM_SHA256"{print $2; exit}' "${meta_file}")"
  if [[ -n "${expected_checksum}" ]]; then
    local actual_checksum
    actual_checksum="$(_snapshot_sha256 "${payload_file}")"
    if [[ "${actual_checksum}" != "${expected_checksum}" ]]; then
      log_error "Checksum verification failed for snapshot '${snap_name}'."
      return 1
    fi
  fi

  if ! "${CONTAINER_ENGINE}" inspect "${container}" >/dev/null 2>&1; then
    log_error "Target container '${container}' not found."
    return 1
  fi

  local engine
  engine="$("${CONTAINER_ENGINE}" inspect -f '{{index .Config.Labels "spindb.engine"}}' "${container}" 2>/dev/null || echo "")"
  if [[ -z "${engine}" ]]; then
    engine="$(awk -F '=' '$1=="ENGINE"{print $2; exit}' "${meta_file}")"
  fi
  engine="$(normalize_engine_name "${engine}")"

  local snapshot_engine
  snapshot_engine="$(awk -F '=' '$1=="ENGINE"{print $2; exit}' "${meta_file}")"
  snapshot_engine="$(normalize_engine_name "${snapshot_engine:-${engine}}")"
  if [[ "${snapshot_engine}" != "${engine}" ]]; then
    log_error "Snapshot '${snap_name}' was created for '${snapshot_engine}', not target engine '${engine}'."
    return 1
  fi

  log_info "Restoring snapshot '${snap_name}' into '${container}' (${engine})..."

  # Materialize decrypted/decompressed payload to a private temporary file if needed.
  local is_compressed is_encrypted restore_file cleanup_restore=""
  is_compressed="$(awk -F '=' '$1=="COMPRESSED"{print $2; exit}' "${meta_file}")"
  is_encrypted="$(awk -F '=' '$1=="ENCRYPTED"{print $2; exit}' "${meta_file}")"
  restore_file="${payload_file}"
  if [[ "${is_encrypted}" == "true" || "${is_compressed}" == "true" ]]; then
    local prev_umask
    prev_umask="$(umask)"
    umask 077
    restore_file="$(mktemp "${sdir}/.restore.XXXXXX")"
    cleanup_restore="${restore_file}"
    cp "${payload_file}" "${restore_file}"
    if [[ "${is_encrypted}" == "true" ]]; then
      if [[ -z "${SPINDB_SNAPSHOT_KEY:-}" ]]; then
        rm -f "${cleanup_restore}"
        umask "${prev_umask}"
        log_error "Snapshot '${snap_name}' is encrypted. Set SPINDB_SNAPSHOT_KEY to restore."
        return 1
      fi
      local dec_file="${restore_file}.dec"
      if ! openssl enc -d -aes-256-cbc -pbkdf2 -pass env:SPINDB_SNAPSHOT_KEY -in "${restore_file}" -out "${dec_file}"; then
        rm -f "${cleanup_restore}" "${dec_file}"
        umask "${prev_umask}"
        log_error "Failed to decrypt snapshot '${snap_name}' (wrong SPINDB_SNAPSHOT_KEY?)."
        return 1
      fi
      mv -f "${dec_file}" "${restore_file}"
    fi
    if [[ "${is_compressed}" == "true" ]]; then
      local raw_file="${restore_file}.raw"
      if ! gzip -dc "${restore_file}" > "${raw_file}"; then
        rm -f "${cleanup_restore}" "${raw_file}"
        umask "${prev_umask}"
        log_error "Failed to decompress snapshot '${snap_name}'."
        return 1
      fi
      mv -f "${raw_file}" "${restore_file}"
    fi
    umask "${prev_umask}"
  fi

  local restore_rc=0
  case "${engine}" in
    postgres|pgvector|postgis|timescaledb)
      local user pass db
      user="$(_snapshot_container_env "${container}" "POSTGRES_USER" "userid")"
      pass="$(_snapshot_container_env "${container}" "POSTGRES_PASSWORD" "P@55w0rd")"
      db="$(_snapshot_container_env "${container}" "POSTGRES_DB" "pgdb")"
      "${CONTAINER_ENGINE}" exec -i -e PGPASSWORD="${pass}" "${container}" psql -v ON_ERROR_STOP=1 -U "${user}" -d "${db}" < "${restore_file}" >/dev/null || restore_rc=$?
      ;;
    mysql|mariadb)
      local user pass db
      user="$(_snapshot_container_env "${container}" "MYSQL_USER|MARIADB_USER" "userid")"
      pass="$(_snapshot_container_env "${container}" "MYSQL_ROOT_PASSWORD|MARIADB_ROOT_PASSWORD|MYSQL_PASSWORD|MARIADB_PASSWORD" "P@55w0rd")"
      db="$(_snapshot_container_env "${container}" "MYSQL_DATABASE|MARIADB_DATABASE" "userdata")"
      # shellcheck disable=SC2016
      "${CONTAINER_ENGINE}" exec -i -e MYSQL_PWD="${pass}" "${container}" sh -c 'if command -v mariadb >/dev/null 2>&1; then mariadb -u root "$2"; else mysql -u root "$2" || mysql -u "$1" "$2"; fi' _ "${user}" "${db}" < "${restore_file}" || restore_rc=$?
      ;;
    redis|valkey)
      "${CONTAINER_ENGINE}" stop "${container}" >/dev/null || restore_rc=$?
      [[ ${restore_rc} -eq 0 ]] && "${CONTAINER_ENGINE}" cp "${restore_file}" "${container}:/data/dump.rdb" || restore_rc=$?
      [[ ${restore_rc} -eq 0 ]] && "${CONTAINER_ENGINE}" start "${container}" >/dev/null || restore_rc=$?
      ;;
    mongodb)
      local user pass
      user="$(_snapshot_container_env "${container}" "MONGO_INITDB_ROOT_USERNAME" "userid")"
      pass="$(_snapshot_container_env "${container}" "MONGO_INITDB_ROOT_PASSWORD" "P@55w0rd")"
      # shellcheck disable=SC2016
      "${CONTAINER_ENGINE}" exec -i -e MONGO_SNAP_USER="${user}" -e MONGO_SNAP_PASS="${pass}" "${container}" sh -c 'exec mongorestore -u "$MONGO_SNAP_USER" -p "$MONGO_SNAP_PASS" --authenticationDatabase admin --drop --archive' < "${restore_file}" >/dev/null || restore_rc=$?
      ;;
    cockroach)
      local db
      db="$(_snapshot_container_env "${container}" "COCKROACH_DATABASE" "userdata")"
      "${CONTAINER_ENGINE}" exec -i "${container}" /cockroach/cockroach sql --insecure --database "${db}" < "${restore_file}" >/dev/null || restore_rc=$?
      ;;
    *)
      [[ -n "${cleanup_restore}" ]] && rm -f "${cleanup_restore}"
      log_error "Snapshot restore is not supported for engine '${engine}'."
      return 1
      ;;
  esac

  [[ -n "${cleanup_restore}" ]] && rm -f "${cleanup_restore}"
  if [[ ${restore_rc} -ne 0 ]]; then
    log_error "Snapshot restore failed (exit ${restore_rc})."
    return "${restore_rc}"
  fi

  log_success "Snapshot '${snap_name}' restored into '${container}'."
}

snapshot_list() {
  local sdir
  sdir="$(get_snapshot_dir)"
  printf "%-30s %-14s %-22s %-10s %s\n" "SNAPSHOT" "ENGINE" "SOURCE" "SIZE" "CREATED"
  printf "%-30s %-14s %-22s %-10s %s\n" "--------" "------" "------" "----" "-------"

  local count=0
  for meta in "${sdir}"/*.meta; do
    [[ -f "${meta}" ]] || continue
    local name engine src created size
    name="$(awk -F '=' '$1=="SNAPSHOT_NAME"{print $2; exit}' "${meta}")"
    engine="$(awk -F '=' '$1=="ENGINE"{print $2; exit}' "${meta}")"
    src="$(awk -F '=' '$1=="CONTAINER"{print $2; exit}' "${meta}")"
    created="$(awk -F '=' '$1=="CREATED_AT"{print $2; exit}' "${meta}")"
    local dat="${meta%.meta}.dat"
    if [[ -f "${dat}" ]]; then
      size="$(wc -c < "${dat}" | tr -d ' ')B"
    else
      size="0B"
    fi
    printf "%-30s %-14s %-22s %-10s %s\n" "${name}" "${engine}" "${src}" "${size}" "${created}"
    count=$((count + 1))
  done

  if [[ ${count} -eq 0 ]]; then
    log_info "No snapshots found in ${sdir}."
  fi
}

snapshot_rm() {
  local snap_name="$1"
  if [[ -z "${snap_name}" ]]; then
    log_error "Snapshot name required. Usage: spinctl snapshot rm <snapshot-name>"
    return 1
  fi
  snap_name="$(_sanitize_snapshot_name "${snap_name}")"
  local sdir
  sdir="$(get_snapshot_dir)"
  if [[ ! -f "${sdir}/${snap_name}.meta" && ! -f "${sdir}/${snap_name}.dat" ]]; then
    log_error "Snapshot '${snap_name}' not found."
    return 1
  fi
  rm -f "${sdir}/${snap_name}.meta" "${sdir}/${snap_name}.dat"
  log_success "Removed snapshot '${snap_name}'."
}

handle_snapshot_command() {
  local subcmd="${1:-list}"
  shift || true

  case "${subcmd,,}" in
    create|save)
      local target_c="" snap_n="" comp="false" enc="false" s3_uri=""
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --compress|-z) comp="true"; shift ;;
          --encrypt) enc="true"; shift ;;
          --s3-uri)
            if [[ $# -lt 2 ]]; then
              log_error "Missing URI after --s3-uri"
              return 1
            fi
            s3_uri="$2"; shift 2 ;;
          *)
            if [[ -z "${target_c}" ]]; then target_c="$1"
            elif [[ -z "${snap_n}" ]]; then snap_n="$1"
            fi
            shift ;;
        esac
      done
      snapshot_create "${target_c}" "${snap_n}" "${comp}" "${enc}" "${s3_uri}"
      ;;
    restore|load)
      snapshot_restore "${1:-}" "${2:-}"
      ;;
    list|ls)
      snapshot_list
      ;;
    rm|remove|delete)
      snapshot_rm "${1:-}"
      ;;
    -h|--help|help)
      echo "Usage: spinctl snapshot <create|restore|list|rm> [ARGS]"
      echo ""
      echo "Subcommands:"
      echo "  create <container> [name] [--compress] [--encrypt] [--s3-uri URI]"
      echo "                              Create a database snapshot (SPINDB_SNAPSHOT_KEY for --encrypt)"
      echo "  restore <container> <name>  Restore a snapshot (auto-decrypts/decompresses)"
      echo "  list                        List all saved snapshots"
      echo "  rm <name>                   Delete a saved snapshot"
      ;;
    *)
      log_error "Unknown snapshot subcommand: ${subcmd}"
      return 1
      ;;
  esac
}
