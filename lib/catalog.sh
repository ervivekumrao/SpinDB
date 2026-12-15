#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.

[[ -n "${_LIB_CATALOG_LOADED:-}" ]] && return 0
_LIB_CATALOG_LOADED=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CATALOG_PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${SCRIPT_DIR}/.." && pwd)}"
ENGINE_CATALOG_FILE="${CATALOG_PROJECT_ROOT}/config/engine-catalog.json"

_catalog_python() {
  command -v python3 >/dev/null 2>&1 && echo python3 || echo python
}

normalize_catalog_engine() {
  "$(_catalog_python)" - "${ENGINE_CATALOG_FILE}" "${1:-}" <<'PY'
import json
import sys

catalog_file, requested = sys.argv[1:3]
with open(catalog_file, "r", encoding="utf-8") as handle:
    engines = json.load(handle)["engines"]

requested = requested.lower().strip()
for canonical, definition in engines.items():
    if requested == canonical or requested in definition.get("aliases", []):
        print(canonical)
        raise SystemExit(0)
print(requested)
PY
}

get_catalog_engine_field() {
  local engine
  engine="$(normalize_catalog_engine "$1")"
  local field="${2:-}"
  "$(_catalog_python)" - "${ENGINE_CATALOG_FILE}" "${engine}" "${field}" <<'PY'
import json
import sys

catalog_file, engine, field = sys.argv[1:4]
with open(catalog_file, "r", encoding="utf-8") as handle:
    engines = json.load(handle)["engines"]
value = engines.get(engine, {}).get(field)
if value is not None:
    if isinstance(value, (dict, list)):
        print(json.dumps(value))
    else:
        print(value)
PY
}

list_catalog_engines() {
  "$(_catalog_python)" - "${ENGINE_CATALOG_FILE}" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as handle:
    engines = json.load(handle)["engines"]
for engine in engines:
    print(engine)
PY
}
