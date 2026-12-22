#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
set -e

_urlencode() {
  local raw="$1"
  local i ch hex
  for (( i=0; i<${#raw}; i++ )); do
    ch="${raw:i:1}"
    case "${ch}" in
      [a-zA-Z0-9.~_-]) printf '%s' "${ch}" ;;
      *)
        printf -v hex '%%%02X' "'${ch}"
        printf '%s' "${hex}"
        ;;
    esac
  done
}

enc_user="$(_urlencode "${MONGO_INITDB_ROOT_USERNAME:-}")"
enc_pass="$(_urlencode "${MONGO_INITDB_ROOT_PASSWORD:-}")"
target_db="${MONGO_INITDB_DATABASE:-mgdb}"
target_coll="${MONGO_INITDB_SCHEMA:-test}"

echo "db.getCollection($(printf "'%s'" "${target_coll//\'/\\\'}")).insertOne({test : { source: 1, cost: 1, part_number: 1 } })" \
  | mongosh --quiet "mongodb://${enc_user}:${enc_pass}@localhost:27017/${target_db}?authSource=admin"
