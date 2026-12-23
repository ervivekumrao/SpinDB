#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
# ==============================================================================
# lib/lifecycle.sh - Container Lifecycle Operations (status, logs, stop, rm)
# ==============================================================================

[[ -n "${_LIB_LIFECYCLE_LOADED:-}" ]] && return 0
_LIB_LIFECYCLE_LOADED=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${SCRIPT_DIR}/.." && pwd)}"

# shellcheck source=lib/versions.sh
source "${PROJECT_ROOT}/lib/versions.sh"
# shellcheck source=lib/studio.sh
source "${PROJECT_ROOT}/lib/studio.sh"
# shellcheck source=lib/snapshot.sh
source "${PROJECT_ROOT}/lib/snapshot.sh"
# shellcheck source=lib/compose.sh
source "${PROJECT_ROOT}/lib/compose.sh"
# shellcheck source=lib/doctor.sh
source "${PROJECT_ROOT}/lib/doctor.sh"
# shellcheck source=lib/extras.sh
source "${PROJECT_ROOT}/lib/extras.sh"

resolve_lifecycle_engine() {
  if [[ -n "${CONTAINER_ENGINE:-}" ]]; then
    return 0
  fi
  if command -v podman >/dev/null 2>&1 && podman info >/dev/null 2>&1; then
    CONTAINER_ENGINE="podman"
  elif command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    CONTAINER_ENGINE="docker"
  elif command -v docker >/dev/null 2>&1; then
    CONTAINER_ENGINE="docker"
  elif command -v podman >/dev/null 2>&1; then
    CONTAINER_ENGINE="podman"
  else
    log_error "Neither operational podman nor docker is available."
    exit 1
  fi
}

_inspect_container_env() {
  local target="$1"
  local pattern="$2"
  local default_val="${3:-}"
  local val
  val="$("${CONTAINER_ENGINE}" inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "${target}" 2>/dev/null | grep -E "^(${pattern})=" | head -n 1 | cut -d= -f2- || true)"
  echo "${val:-${default_val}}"
}

_json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\t'/\\t}"
  s="${s//$'\r'/}"
  printf '%s' "${s}"
}

_urlencode() {
  local raw="$1"
  local py_cmd=""
  command -v python3 >/dev/null 2>&1 && py_cmd="python3" || { command -v python >/dev/null 2>&1 && py_cmd="python"; }
  if [[ -n "${py_cmd}" ]]; then
    "${py_cmd}" -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""), end="")' "${raw}"
  else
    # Pure-Bash RFC 3986 fallback
    local i ch out="" hex
    local LC_ALL=C
    for (( i=0; i<${#raw}; i++ )); do
      ch="${raw:i:1}"
      case "${ch}" in
        [a-zA-Z0-9.~_-]) out+="${ch}" ;;
        *) printf -v hex '%%%02X' "'${ch}"; out+="${hex}" ;;
      esac
    done
    printf '%s' "${out}"
  fi
}

seed_database_container() {
  local target="$1"
  local seed_file="$2"

  if [[ -z "${target}" || -z "${seed_file}" ]]; then
    log_error "Container name and seed file required. Usage: spinctl seed <container> <file.sql>"
    return 1
  fi
  if [[ ! -f "${seed_file}" ]]; then
    log_error "Seed file not found: ${seed_file}"
    return 1
  fi
  if ! "${CONTAINER_ENGINE}" inspect "${target}" >/dev/null 2>&1; then
    log_error "Container '${target}' not found."
    return 1
  fi

  local engine_type
  engine_type="$("${CONTAINER_ENGINE}" inspect -f '{{index .Config.Labels "spindb.engine"}}' "${target}" 2>/dev/null || echo "")"
  engine_type="$(normalize_engine_name "${engine_type:-postgres}")"

  log_info "Seeding '${target}' (${engine_type}) from '${seed_file}'..."

  case "${engine_type}" in
    postgres|pgvector|postgis|timescaledb)
      local user pass db
      user="$(_inspect_container_env "${target}" "POSTGRES_USER" "userid")"
      pass="$(_inspect_container_env "${target}" "POSTGRES_PASSWORD" "P@55w0rd")"
      db="$(_inspect_container_env "${target}" "POSTGRES_DB" "pgdb")"
      "${CONTAINER_ENGINE}" exec -i -e PGPASSWORD="${pass}" "${target}" psql -v ON_ERROR_STOP=1 -U "${user}" -d "${db}" < "${seed_file}"
      ;;
    mysql|mariadb)
      local user pass db
      user="$(_inspect_container_env "${target}" "MYSQL_USER|MARIADB_USER" "userid")"
      pass="$(_inspect_container_env "${target}" "MYSQL_ROOT_PASSWORD|MARIADB_ROOT_PASSWORD|MYSQL_PASSWORD|MARIADB_PASSWORD" "P@55w0rd")"
      db="$(_inspect_container_env "${target}" "MYSQL_DATABASE|MARIADB_DATABASE" "userdata")"
      # shellcheck disable=SC2016
      "${CONTAINER_ENGINE}" exec -i -e MYSQL_PWD="${pass}" "${target}" sh -c 'if command -v mariadb >/dev/null 2>&1; then mariadb -u root "$2"; else mysql -u root "$2" || mysql -u "$1" "$2"; fi' _ "${user}" "${db}" < "${seed_file}"
      ;;
    clickhouse)
      local user pass db
      user="$(_inspect_container_env "${target}" "CLICKHOUSE_USER" "userid")"
      pass="$(_inspect_container_env "${target}" "CLICKHOUSE_PASSWORD" "P@55w0rd")"
      db="$(_inspect_container_env "${target}" "CLICKHOUSE_DB" "userdata")"
      "${CONTAINER_ENGINE}" exec -i -e CLICKHOUSE_PASSWORD="${pass}" "${target}" clickhouse-client --user "${user}" --password "${pass}" --database "${db}" --multiquery < "${seed_file}"
      ;;
    cockroach)
      local db
      db="$(_inspect_container_env "${target}" "COCKROACH_DATABASE" "userdata")"
      "${CONTAINER_ENGINE}" exec -i "${target}" /cockroach/cockroach sql --insecure --database "${db}" < "${seed_file}"
      ;;
    mssql)
      local pass db
      pass="$(_inspect_container_env "${target}" "MSSQL_SA_PASSWORD" "P@55w0rd")"
      db="$(_inspect_container_env "${target}" "MSSQL_DB" "mssql")"
      # shellcheck disable=SC2016
      "${CONTAINER_ENGINE}" exec -i -e SQLCMDPASSWORD="${pass}" "${target}" bash -c 'if [ -f /opt/mssql-tools18/bin/sqlcmd ]; then /opt/mssql-tools18/bin/sqlcmd -C -S localhost -U sa -d "$1"; else /opt/mssql-tools/bin/sqlcmd -S localhost -U sa -d "$1"; fi' _ "${db}" < "${seed_file}"
      ;;
    mongodb)
      local user pass db
      user="$(_inspect_container_env "${target}" "MONGO_INITDB_ROOT_USERNAME" "userid")"
      pass="$(_inspect_container_env "${target}" "MONGO_INITDB_ROOT_PASSWORD" "P@55w0rd")"
      db="$(_inspect_container_env "${target}" "MONGO_INITDB_DATABASE" "mgdb")"
      # shellcheck disable=SC2016
      "${CONTAINER_ENGINE}" exec -i -e MONGO_SEED_USER="${user}" -e MONGO_SEED_PASS="${pass}" -e MONGO_SEED_DB="${db}" "${target}" sh -c 'exec mongosh --quiet --username "$MONGO_SEED_USER" --password "$MONGO_SEED_PASS" --authenticationDatabase admin "$MONGO_SEED_DB"' < "${seed_file}"
      ;;
    redis|valkey)
      local pass
      pass="$(_inspect_container_env "${target}" "VALKEY_PASSWORD|REDIS_PASSWORD" "")"
      if [[ -n "${pass}" && "${pass}" != "REDIS_PASSWORD_VALUE" ]]; then
        # shellcheck disable=SC2016
        "${CONTAINER_ENGINE}" exec -i -e REDISCLI_AUTH="${pass}" "${target}" sh -c 'if command -v valkey-cli >/dev/null 2>&1; then exec valkey-cli; else exec redis-cli; fi' < "${seed_file}"
      else
        # shellcheck disable=SC2016
        "${CONTAINER_ENGINE}" exec -i "${target}" sh -c 'if command -v valkey-cli >/dev/null 2>&1; then exec valkey-cli; else exec redis-cli; fi' < "${seed_file}"
      fi
      ;;
    *)
      log_error "Seed execution is not supported for engine '${engine_type}'."
      return 1
      ;;
  esac

  log_success "Seed file '${seed_file}' applied cleanly to '${target}'."
}

_print_status_json() {
  local target="${1:-}"
  local filter_args=()
  if [[ -n "${target}" && "${target}" != "all" ]]; then
    filter_args=("--filter" "name=${target}")
  else
    local labeled_count
    labeled_count="$("${CONTAINER_ENGINE}" ps -a --filter "label=app=spindb" --format '{{.Names}}' 2>/dev/null | wc -l || echo "0")"
    if [[ "${labeled_count}" -gt 0 ]]; then
      filter_args=("--filter" "label=app=spindb")
    fi
  fi

  local items=()
  while IFS='|' read -r cname cimage cstatus cports clabels; do
    [[ -z "${cname}" ]] && continue
    local cengine=""
    if [[ "${clabels}" =~ spindb\.engine[:=]([a-zA-Z0-9_.-]+) ]]; then
      cengine="${BASH_REMATCH[1]}"
    elif [[ "${clabels}" == *"spindb.engine"* ]] || command -v "${CONTAINER_ENGINE}" >/dev/null 2>&1; then
      cengine="$("${CONTAINER_ENGINE}" inspect -f '{{index .Config.Labels "spindb.engine"}}' "${cname}" 2>/dev/null || echo "")"
    fi
    items+=("{\"name\":\"$(_json_escape "${cname}")\",\"engine\":\"$(_json_escape "${cengine}")\",\"image\":\"$(_json_escape "${cimage}")\",\"status\":\"$(_json_escape "${cstatus}")\",\"ports\":\"$(_json_escape "${cports}")\"}")
  done < <("${CONTAINER_ENGINE}" ps -a "${filter_args[@]}" --format '{{.Names}}|{{.Image}}|{{.Status}}|{{.Ports}}|{{.Labels}}' 2>/dev/null || true)

  local joined=""
  if [[ ${#items[@]} -gt 0 ]]; then
    local old_ifs="$IFS"
    IFS=','
    joined="${items[*]}"
    IFS="$old_ifs"
  fi
  printf '{"status":"ok","engine":"%s","containers":[%s]}\n' "$(_json_escape "${CONTAINER_ENGINE}")" "${joined}"
}

handle_lifecycle_command() {
  local action="$1"
  local target="${2:-}"

  case "${action}" in
    studio|ui|web)
      shift 1
      launch_studio "$@"
      exit 0
      ;;
    doctor)
      run_doctor
      exit $?
      ;;
    completions|completion)
      print_shell_completions "${target:-bash}"
      exit $?
      ;;
    mcp)
      shift 1
      launch_mcp_server "$@"
      exit $?
      ;;
    versions|list-versions|list_versions)
      local engine="${target}"
      local filter="${3:-}"
      local refresh=false
      local offline=false
      local json_mode=false
      for arg in "$@"; do
        if [[ "${arg,,}" == "--refresh" || "${arg,,}" == "--no-cache" ]]; then
          refresh=true
        elif [[ "${arg,,}" == "--offline" ]]; then
          offline=true
        elif [[ "${arg,,}" == "--json" ]]; then
          json_mode=true
        fi
      done
      if [[ "${engine,,}" == "--refresh" || "${engine,,}" == "--no-cache" || "${engine,,}" == "--offline" || "${engine,,}" == "--json" ]]; then
        engine=""
      fi
      if [[ "${filter,,}" == "--refresh" || "${filter,,}" == "--no-cache" || "${filter,,}" == "--offline" || "${filter,,}" == "--json" ]]; then
        filter=""
      fi
      if [[ "${json_mode}" == "true" ]]; then
        get_engine_versions_json "${engine:-postgres}"
        exit 0
      fi
      if [[ -z "${engine}" || "${engine}" == "all" ]]; then
        list_all_supported_engines_matrix "${refresh}" "${offline}"
      else
        list_engine_versions "${engine}" "${filter}" "${refresh}" "${offline}"
      fi
      exit 0
      ;;
  esac

  resolve_lifecycle_engine

  case "${action}" in
    up|down|compose)
      handle_compose_command "$@"
      exit $?
      ;;

    snapshot)
      shift 1
      handle_snapshot_command "$@"
      exit $?
      ;;

    seed)
      seed_database_container "${2:-}" "${3:-}"
      exit $?
      ;;

    branch)
      shift 1
      handle_branch_command "$@"
      exit $?
      ;;

    migrate)
      shift 1
      handle_migrate_command "$@"
      exit $?
      ;;

    prune)
      local expired_only=false
      for arg in "$@"; do
        if [[ "${arg,,}" == "--expired" ]]; then
          expired_only=true
        fi
      done
      local now
      now="$(date +%s)"
      local removed=0
      while IFS=$'\t' read -r cid cname cstatus; do
        [[ -z "${cid}" ]] && continue
        if [[ "${expired_only}" == "true" ]]; then
          local exp
          exp="$("${CONTAINER_ENGINE}" inspect -f '{{index .Config.Labels "spindb.expires_at"}}' "${cid}" 2>/dev/null || echo "")"
          if [[ -n "${exp}" && "${exp}" =~ ^[0-9]+$ && "${now}" -ge "${exp}" ]]; then
            log_info "Removing expired container '${cname}'..."
            "${CONTAINER_ENGINE}" rm -f "${cid}" >/dev/null 2>&1 || true
            removed=$((removed + 1))
          fi
        else
          if [[ "${cstatus,,}" != *"up"* && "${cstatus,,}" != *"running"* ]]; then
            log_info "Removing stopped container '${cname}'..."
            "${CONTAINER_ENGINE}" rm -f "${cid}" >/dev/null 2>&1 || true
            removed=$((removed + 1))
          fi
        fi
      done < <("${CONTAINER_ENGINE}" ps -a --filter "label=app=spindb" --format $'{{.ID}}\t{{.Names}}\t{{.Status}}' 2>/dev/null || true)
      log_success "Pruned ${removed} SpinDB container(s)."
      exit 0
      ;;

    status)
      local json_mode=false
      local status_target=""
      shift 1
      for arg in "$@"; do
        if [[ "${arg,,}" == "--json" ]]; then
          json_mode=true
        elif [[ -z "${status_target}" ]]; then
          status_target="${arg}"
        fi
      done

      if [[ "${json_mode}" == "true" ]]; then
        _print_status_json "${status_target}"
        exit 0
      fi

      if [[ -n "${status_target}" && "${status_target}" != "all" ]]; then
        log_info "Status for container '${status_target}' (${CONTAINER_ENGINE}):"
        "${CONTAINER_ENGINE}" ps -a --filter "name=${status_target}"
      else
        log_info "All SpinDB managed containers (${CONTAINER_ENGINE}):"
        local labeled_count
        labeled_count="$("${CONTAINER_ENGINE}" ps -a --filter "label=app=spindb" --format '{{.Names}}' 2>/dev/null | wc -l || echo "0")"
        if [[ "${labeled_count}" -gt 0 ]]; then
          "${CONTAINER_ENGINE}" ps -a --filter "label=app=spindb" --format "table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}"
        else
          # Fallback to general container list
          "${CONTAINER_ENGINE}" ps -a --format "table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}"
        fi
      fi
      exit 0
      ;;

    start)
      if [[ -z "${target}" ]]; then
        log_error "Target container name required for 'start'. Usage: spinctl start <name>"
        exit 1
      fi
      log_info "Starting container '${target}'..."
      "${CONTAINER_ENGINE}" start "${target}"
      exit 0
      ;;

    restart)
      if [[ -z "${target}" ]]; then
        log_error "Target container name required for 'restart'. Usage: spinctl restart <name>"
        exit 1
      fi
      log_info "Restarting container '${target}'..."
      "${CONTAINER_ENGINE}" restart "${target}"
      exit 0
      ;;

    stop)
      if [[ "${target}" == "--all" || "${target}" == "all" ]]; then
        log_info "Stopping all SpinDB containers..."
        local ids
        ids="$("${CONTAINER_ENGINE}" ps -q --filter "label=app=spindb" 2>/dev/null || true)"
        if [[ -n "${ids}" ]]; then
          echo "${ids}" | xargs -r "${CONTAINER_ENGINE}" stop
        fi
        exit 0
      fi
      if [[ -z "${target}" ]]; then
        log_error "Target container name required for 'stop'. Usage: spinctl stop <name|--all>"
        exit 1
      fi
      log_info "Stopping container '${target}'..."
      "${CONTAINER_ENGINE}" stop "${target}"
      exit 0
      ;;

    logs)
      if [[ -z "${target}" ]]; then
        log_error "Target container name required for 'logs'. Usage: spinctl logs <name>"
        exit 1
      fi
      log_info "Following logs for '${target}'..."
      "${CONTAINER_ENGINE}" logs -f "${target}"
      exit 0
      ;;

    rm|remove)
      if [[ "${target}" == "--all" || "${target}" == "all" ]]; then
        log_info "Removing all SpinDB containers..."
        local ids
        ids="$("${CONTAINER_ENGINE}" ps -a -q --filter "label=app=spindb" 2>/dev/null || true)"
        if [[ -n "${ids}" ]]; then
          echo "${ids}" | xargs -r "${CONTAINER_ENGINE}" rm -f
        fi
        exit 0
      fi
      if [[ -z "${target}" ]]; then
        log_error "Target container name required for 'rm'. Usage: spinctl rm <name|--all>"
        exit 1
      fi
      log_info "Stopping and removing container '${target}'..."
      "${CONTAINER_ENGINE}" rm -f "${target}"
      exit 0
      ;;

    connect|cli)
      if [[ -z "${target}" ]]; then
        log_error "Target container name required for 'connect'. Usage: spinctl connect <container-name>"
        exit 1
      fi
      log_info "Connecting interactive terminal to '${target}'..."
      local engine_type
      engine_type="$("${CONTAINER_ENGINE}" inspect -f '{{index .Config.Labels "spindb.engine"}}' "${target}" 2>/dev/null || echo "")"
      engine_type="$(normalize_engine_name "${engine_type}")"

      # shellcheck disable=SC2016
      case "${engine_type}" in
        postgres|pgvector|postgis|timescaledb)
          "${CONTAINER_ENGINE}" exec -it "${target}" sh -c 'PGPASSWORD="${POSTGRES_PASSWORD:-}" psql -U "${POSTGRES_USER:-postgres}" -d "${POSTGRES_DB:-postgres}"' || \
          "${CONTAINER_ENGINE}" exec -it "${target}" sh
          ;;
        mysql)
          "${CONTAINER_ENGINE}" exec -it "${target}" sh -c 'MYSQL_PWD="${MYSQL_PASSWORD:-${MYSQL_ROOT_PASSWORD:-P@55w0rd}}" mysql -u "${MYSQL_USER:-root}" "${MYSQL_DATABASE:-userdata}"' || \
          "${CONTAINER_ENGINE}" exec -it "${target}" sh
          ;;
        mariadb)
          "${CONTAINER_ENGINE}" exec -it "${target}" sh -c 'MYSQL_PWD="${MARIADB_PASSWORD:-${MARIADB_ROOT_PASSWORD:-P@55w0rd}}" mariadb -u "${MARIADB_USER:-root}" "${MARIADB_DATABASE:-userdata}" || MYSQL_PWD="${MARIADB_PASSWORD:-${MARIADB_ROOT_PASSWORD:-P@55w0rd}}" mysql -u "${MARIADB_USER:-root}" "${MARIADB_DATABASE:-userdata}"' || \
          "${CONTAINER_ENGINE}" exec -it "${target}" sh
          ;;
        redis|valkey)
          "${CONTAINER_ENGINE}" exec -it "${target}" sh -c 'if command -v valkey-cli >/dev/null 2>&1; then cli=valkey-cli; else cli=redis-cli; fi; pw="${VALKEY_PASSWORD:-${REDIS_PASSWORD:-}}"; if [ -n "$pw" ] && [ "$pw" != "REDIS_PASSWORD_VALUE" ]; then REDISCLI_AUTH="$pw" "$cli"; else "$cli"; fi' || \
          "${CONTAINER_ENGINE}" exec -it "${target}" sh
          ;;
        libsql)
          "${CONTAINER_ENGINE}" exec -it "${target}" sh -c 'if command -v sqld >/dev/null 2>&1; then echo "libSQL HTTP endpoint active on port 8089 (/v2/pipeline). Opening shell..."; fi; exec sh' || \
          "${CONTAINER_ENGINE}" exec -it "${target}" sh
          ;;
        mongodb)
          "${CONTAINER_ENGINE}" exec -it "${target}" sh -c 'if [ -n "${MONGO_INITDB_ROOT_USERNAME:-}" ]; then mongosh -u "${MONGO_INITDB_ROOT_USERNAME}" -p "${MONGO_INITDB_ROOT_PASSWORD}" --authenticationDatabase admin "${MONGO_INITDB_DATABASE:-mgdb}"; else mongosh "${MONGO_INITDB_DATABASE:-mgdb}"; fi' || \
          "${CONTAINER_ENGINE}" exec -it "${target}" sh
          ;;
        oracle)
          "${CONTAINER_ENGINE}" exec -it "${target}" sh -c 'if command -v sqlplus >/dev/null 2>&1; then sqlplus admin/"${ADMIN_PASSWORD:-0raclePa55w0rd}"@localhost:1521/FREEPDB1 2>/dev/null || sqlplus admin/"${ADMIN_PASSWORD:-0raclePa55w0rd}"@localhost:1521/oracledb 2>/dev/null || sqlplus; else bash; fi' || \
          "${CONTAINER_ENGINE}" exec -it "${target}" bash
          ;;
        db2)
          "${CONTAINER_ENGINE}" exec -it "${target}" bash -c 'su - "${DB2INSTANCE:-db2inst}"' || \
          "${CONTAINER_ENGINE}" exec -it "${target}" bash
          ;;
        clickhouse)
          "${CONTAINER_ENGINE}" exec -it "${target}" sh -c 'clickhouse-client --user "${CLICKHOUSE_USER:-default}" --password "${CLICKHOUSE_PASSWORD:-}" --database "${CLICKHOUSE_DB:-default}"' || \
          "${CONTAINER_ENGINE}" exec -it "${target}" clickhouse-client || \
          "${CONTAINER_ENGINE}" exec -it "${target}" sh
          ;;
        cockroach)
          "${CONTAINER_ENGINE}" exec -it "${target}" /cockroach/cockroach sql --insecure || "${CONTAINER_ENGINE}" exec -it "${target}" sh
          ;;
        mssql)
          "${CONTAINER_ENGINE}" exec -it "${target}" bash -c 'export SQLCMDPASSWORD="${MSSQL_SA_PASSWORD}"; if [ -f /opt/mssql-tools18/bin/sqlcmd ]; then /opt/mssql-tools18/bin/sqlcmd -C -S localhost -U sa; else /opt/mssql-tools/bin/sqlcmd -S localhost -U sa; fi' || \
          "${CONTAINER_ENGINE}" exec -it "${target}" bash
          ;;
        databricks)
          "${CONTAINER_ENGINE}" exec -it "${target}" bash -c 'if [ -x /opt/spark/bin/beeline ]; then /opt/spark/bin/beeline -u "jdbc:hive2://localhost:10000/userdata;auth=noSasl"; else bash; fi' || \
          "${CONTAINER_ENGINE}" exec -it "${target}" sh
          ;;
        *)
          # Fallback to interactive shell
          "${CONTAINER_ENGINE}" exec -it "${target}" bash 2>/dev/null || "${CONTAINER_ENGINE}" exec -it "${target}" sh
          ;;
      esac
      exit 0
      ;;

    env)
      if [[ -z "${target}" ]]; then
        log_error "Target container name required for 'env'. Usage: spinctl env <container-name> [--format env|json|jdbc] [--mask]"
        exit 1
      fi
      local fmt="env"
      local mask_secrets=false
      shift 2 || true
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --json) fmt="json"; shift 1 ;;
          --jdbc) fmt="jdbc"; shift 1 ;;
          --mask|--redact) mask_secrets=true; shift 1 ;;
          --format)
            fmt="${2:-env}"
            shift 2 || shift 1
            ;;
          *) shift 1 ;;
        esac
      done

      local engine_type default_port ports host_port db_name db_user db_pass jdbc_url db_url
      local enc_user enc_pass enc_db disp_pass uri_pass
      engine_type="$("${CONTAINER_ENGINE}" inspect -f '{{index .Config.Labels "spindb.engine"}}' "${target}" 2>/dev/null || echo "database")"
      engine_type="$(normalize_engine_name "${engine_type}")"
      default_port="$(get_default_port_for_engine "${engine_type}")"
      ports="$("${CONTAINER_ENGINE}" port "${target}" "${default_port}" 2>/dev/null || true)"
      if [[ -z "${ports}" ]]; then
        ports="$("${CONTAINER_ENGINE}" port "${target}" 2>/dev/null || echo "")"
      fi
      host_port="$(echo "${ports}" | head -n 1 | awk -F ':' '{print $NF}' || echo "")"
      [[ -z "${host_port}" ]] && host_port="${default_port}"

      db_name="$(_inspect_container_env "${target}" "POSTGRES_DB|MYSQL_DATABASE|MARIADB_DATABASE|CLICKHOUSE_DB|MONGO_INITDB_DATABASE|MSSQL_DB|DBNAME|SNOWFLAKE_DATABASE" "localdb")"
      db_user="$(_inspect_container_env "${target}" "POSTGRES_USER|MYSQL_USER|MARIADB_USER|CLICKHOUSE_USER|MONGO_INITDB_ROOT_USERNAME|DB2INSTANCE|SNOWFLAKE_USER" "userid")"
      db_pass="$(_inspect_container_env "${target}" "POSTGRES_PASSWORD|MYSQL_PASSWORD|MARIADB_PASSWORD|CLICKHOUSE_PASSWORD|MONGO_INITDB_ROOT_PASSWORD|MSSQL_SA_PASSWORD|ADMIN_PASSWORD|DB2INST1_PASSWORD|VALKEY_PASSWORD|REDIS_PASSWORD|SNOWFLAKE_PASSWORD" "P@55w0rd")"

      if [[ ( "${engine_type}" == "redis" || "${engine_type}" == "valkey" ) && ( -z "${db_pass}" || "${db_pass}" == "REDIS_PASSWORD_VALUE" ) ]]; then
        db_pass=""
      fi

      disp_pass="${db_pass}"
      if [[ "${mask_secrets}" == "true" && -n "${disp_pass}" ]]; then
        disp_pass="********"
      fi
      enc_user="$(_urlencode "${db_user}")"
      enc_db="$(_urlencode "${db_name}")"
      if [[ "${mask_secrets}" == "true" && -n "${db_pass}" ]]; then
        uri_pass="********"
      else
        uri_pass="$(_urlencode "${db_pass}")"
      fi
      enc_pass="${uri_pass}"

      case "${engine_type}" in
        postgres|pgvector|postgis|timescaledb)
          jdbc_url="jdbc:postgresql://127.0.0.1:${host_port}/${enc_db}"
          db_url="postgresql://${enc_user}:${enc_pass}@127.0.0.1:${host_port}/${enc_db}"
          ;;
        mysql)
          jdbc_url="jdbc:mysql://127.0.0.1:${host_port}/${enc_db}?allowPublicKeyRetrieval=true&useSSL=false"
          db_url="mysql://${enc_user}:${enc_pass}@127.0.0.1:${host_port}/${enc_db}"
          ;;
        mariadb)
          jdbc_url="jdbc:mariadb://127.0.0.1:${host_port}/${enc_db}"
          db_url="mariadb://${enc_user}:${enc_pass}@127.0.0.1:${host_port}/${enc_db}"
          ;;
        mssql)
          db_user="sa"
          enc_user="sa"
          db_name="${db_name:-mssql}"
          enc_db="$(_urlencode "${db_name}")"
          jdbc_url="jdbc:sqlserver://127.0.0.1:${host_port};databaseName=${db_name};trustServerCertificate=true;"
          db_url="sqlserver://${enc_user}:${enc_pass}@127.0.0.1:${host_port}?database=${enc_db}"
          ;;
        oracle)
          db_user="admin"
          enc_user="admin"
          db_name="oracledb"
          jdbc_url="jdbc:oracle:thin:@//127.0.0.1:${host_port}/${db_name}"
          db_url="oracle://${enc_user}:${enc_pass}@127.0.0.1:${host_port}/${db_name}"
          ;;
        db2)
          db_user="db2inst"
          enc_user="db2inst"
          jdbc_url="jdbc:db2://127.0.0.1:${host_port}/${enc_db}"
          db_url="db2://${enc_user}:${enc_pass}@127.0.0.1:${host_port}/${enc_db}"
          ;;
        mongodb)
          jdbc_url="jdbc:mongodb://${enc_user}:${enc_pass}@127.0.0.1:${host_port}/${enc_db}?authSource=admin"
          db_url="mongodb://${enc_user}:${enc_pass}@127.0.0.1:${host_port}/${enc_db}?authSource=admin"
          ;;
        redis)
          db_user="default"
          db_name="0"
          if [[ -n "${db_pass}" ]]; then
            jdbc_url="redis://:${enc_pass}@127.0.0.1:${host_port}/0"
          else
            jdbc_url="redis://127.0.0.1:${host_port}/0"
          fi
          db_url="${jdbc_url}"
          ;;
        valkey)
          db_user="default"
          db_name="0"
          if [[ -n "${db_pass}" ]]; then
            jdbc_url="redis://:${enc_pass}@127.0.0.1:${host_port}/0"
            db_url="valkey://:${enc_pass}@127.0.0.1:${host_port}/0"
          else
            jdbc_url="redis://127.0.0.1:${host_port}/0"
            db_url="valkey://127.0.0.1:${host_port}/0"
          fi
          ;;
        clickhouse)
          jdbc_url="jdbc:ch://127.0.0.1:${host_port}/${enc_db}"
          db_url="http://${enc_user}:${enc_pass}@127.0.0.1:${host_port}/${enc_db}"
          ;;
        cockroach)
          db_user="root"
          db_name="defaultdb"
          jdbc_url="jdbc:postgresql://127.0.0.1:${host_port}/${db_name}?sslmode=disable"
          db_url="postgresql://${db_user}@127.0.0.1:${host_port}/${db_name}?sslmode=disable"
          ;;
        snowflake)
          jdbc_url="jdbc:snowflake://127.0.0.1:${host_port}/?db=USERDATA&schema=PUBLIC&warehouse=COMPUTE_WH&ssl=off"
          db_url="http://127.0.0.1:${host_port}"
          ;;
        duckdb)
          jdbc_url="jdbc:duckdb:/data/spindb.duckdb"
          db_url="http://127.0.0.1:${host_port}"
          ;;
        libsql)
          jdbc_url="http://127.0.0.1:${host_port}"
          db_url="libsql://127.0.0.1:${host_port}"
          ;;
        databricks)
          jdbc_url="jdbc:hive2://127.0.0.1:${host_port}/${enc_db};auth=noSasl"
          db_url="${jdbc_url}"
          ;;
        *)
          jdbc_url="jdbc:${engine_type}://127.0.0.1:${host_port}/${enc_db}"
          db_url="${engine_type}://127.0.0.1:${host_port}/${enc_db}"
          ;;
      esac

      case "${fmt,,}" in
        json)
          local py_cmd=""
          command -v python3 >/dev/null 2>&1 && py_cmd="python3" || { command -v python >/dev/null 2>&1 && py_cmd="python"; }
          if [[ -n "${py_cmd}" ]]; then
            "${py_cmd}" -c 'import json,sys; keys=("container","engine","host","port","database","user","password","databaseUrl","jdbcUrl"); print(json.dumps(dict(zip(keys, sys.argv[1:])), separators=(",",":")))' \
              "${target}" "${engine_type}" "127.0.0.1" "${host_port}" "${db_name}" "${db_user}" "${disp_pass}" "${db_url}" "${jdbc_url}"
          else
            printf '{"container":"%s","engine":"%s","host":"127.0.0.1","port":"%s","database":"%s","user":"%s","password":"%s","databaseUrl":"%s","jdbcUrl":"%s"}\n' \
              "$(_json_escape "${target}")" "$(_json_escape "${engine_type}")" "$(_json_escape "${host_port}")" \
              "$(_json_escape "${db_name}")" "$(_json_escape "${db_user}")" "$(_json_escape "${disp_pass}")" \
              "$(_json_escape "${db_url}")" "$(_json_escape "${jdbc_url}")"
          fi
          ;;
        jdbc)
          printf '%s\n' "${jdbc_url}"
          ;;
        *)
          printf "# SpinDB Connection Environment for: %s (%s)\n" "${target}" "${engine_type}"
          printf "DATABASE_HOST=127.0.0.1\n"
          printf "DATABASE_PORT=%s\n" "${host_port}"
          printf "DATABASE_NAME=%s\n" "${db_name}"
          printf "DATABASE_USER=%s\n" "${db_user}"
          printf "DATABASE_PASSWORD=%s\n" "${disp_pass}"
          printf "DATABASE_URL=%s\n" "${db_url}"
          printf "JDBC_URL=%s\n" "${jdbc_url}"
          ;;
      esac
      exit 0
      ;;
  esac
}
