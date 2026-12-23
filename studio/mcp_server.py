#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
"""Stdio JSON-RPC 2.0 MCP server exposing read-only SpinDB tools."""

import json
import sys
from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parent.parent
if str(PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(PROJECT_ROOT))

from studio.engines import build_fk_graph_query  # noqa: E402
from studio.security import (  # noqa: E402
    _redact_container,
    _validate_container_name,
    detect_destructive_sql,
)
from studio.server import (  # noqa: E402
    execute_database_query,
    get_running_containers,
    get_schema_tables,
)

MCP_PROTOCOL_VERSION = "2024-11-05"

TOOL_DEFINITIONS = [
    {
        "name": "spindb_list_containers",
        "description": "List running and stopped SpinDB-managed database containers with redacted credentials.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "runtime": {"type": "string", "description": "Optional runtime filter: docker or podman."},
            },
        },
    },
    {
        "name": "spindb_env_masked",
        "description": "Return connection metadata and redacted JDBC URL for a specific container.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "container": {"type": "string", "description": "Target container name."},
            },
            "required": ["container"],
        },
    },
    {
        "name": "spindb_list_tables",
        "description": "List schemas and tables/collections inside a running database container.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "container": {"type": "string", "description": "Target container name."},
                "engine": {"type": "string", "description": "Optional engine override."},
            },
            "required": ["container"],
        },
    },
    {
        "name": "spindb_er_diagram",
        "description": "Return tables and foreign-key relationship edges for a running database container.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "container": {"type": "string", "description": "Target container name."},
                "engine": {"type": "string", "description": "Optional engine override."},
            },
            "required": ["container"],
        },
    },
    {
        "name": "spindb_query_readonly",
        "description": "Execute a read-only query against a running database container. Mutating keywords are blocked.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "container": {"type": "string", "description": "Target container name."},
                "query": {"type": "string", "description": "Read-only SQL or query string."},
                "engine": {"type": "string", "description": "Optional engine override."},
            },
            "required": ["container", "query"],
        },
    },
]


def _find_container(name):
    cname = _validate_container_name(name)
    containers = get_running_containers()
    for item in containers:
        if item.get("name") == cname:
            return item
    raise ValueError(f"Container '{cname}' not found.")


def _call_tool(name, arguments):
    args = arguments or {}
    if name == "spindb_list_containers":
        runtime = args.get("runtime")
        runtime = runtime if runtime in ("docker", "podman") else None
        containers = [_redact_container(c) for c in get_running_containers(engine=runtime)]
        return {"containers": containers}, False

    if name == "spindb_env_masked":
        info = _find_container(args.get("container", ""))
        return _redact_container(info), False

    if name == "spindb_list_tables":
        info = _find_container(args.get("container", ""))
        engine = (args.get("engine") or info.get("engine") or "postgres").lower()
        tables = get_schema_tables(engine, info["name"], info)
        return {"container": info["name"], "engine": engine, "tables": tables}, False

    if name == "spindb_er_diagram":
        info = _find_container(args.get("container", ""))
        engine = (args.get("engine") or info.get("engine") or "postgres").lower()
        tables = get_schema_tables(engine, info["name"], info)
        fk_query = build_fk_graph_query(engine)
        edges = []
        if fk_query:
            res = execute_database_query(engine, info["name"], fk_query, info)
            if res.get("status") == "ok":
                for row in res.get("rows", []):
                    if len(row) >= 4 and row[2]:
                        edges.append({
                            "fromTable": str(row[0]),
                            "fromColumn": str(row[1]),
                            "toTable": str(row[2]),
                            "toColumn": str(row[3]),
                        })
        return {"container": info["name"], "engine": engine, "tables": tables, "edges": edges}, False

    if name == "spindb_query_readonly":
        query = (args.get("query") or "").strip()
        if not query:
            raise ValueError("Query must not be empty.")
        blocked, reason = detect_destructive_sql(query)
        if blocked:
            return {"status": "blocked", "message": f"Read-only guard rejected query: {reason}"}, True
        info = _find_container(args.get("container", ""))
        engine = (args.get("engine") or info.get("engine") or "postgres").lower()
        res = execute_database_query(engine, info["name"], query, info)
        return res, res.get("status") != "ok"

    return {"status": "error", "message": f"Unknown tool: {name}"}, True


def handle_jsonrpc_message(msg):
    """Processes one parsed JSON-RPC 2.0 request and returns a response dict (or None for notifications)."""
    if not isinstance(msg, dict):
        return {"jsonrpc": "2.0", "id": None, "error": {"code": -32600, "message": "Invalid Request"}}

    req_id = msg.get("id")
    method = msg.get("method", "")
    params = msg.get("params") or {}

    if method == "notifications/initialized" or (method.startswith("notifications/") and req_id is None):
        return None

    if method == "initialize":
        return {
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "protocolVersion": MCP_PROTOCOL_VERSION,
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "spindb-mcp", "version": "1.0.0"},
            },
        }

    if method == "ping":
        return {"jsonrpc": "2.0", "id": req_id, "result": {}}

    if method == "tools/list":
        return {"jsonrpc": "2.0", "id": req_id, "result": {"tools": TOOL_DEFINITIONS}}

    if method == "tools/call":
        tool_name = params.get("name", "")
        tool_args = params.get("arguments") or {}
        try:
            payload, is_error = _call_tool(tool_name, tool_args)
        except Exception as exc:
            payload, is_error = {"status": "error", "message": str(exc)}, True
        return {
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "content": [{"type": "text", "text": json.dumps(payload, indent=2)}],
                "isError": is_error,
            },
        }

    return {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32601, "message": f"Method not found: {method}"}}


def main():
    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except json.JSONDecodeError as exc:
            resp = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": f"Parse error: {exc}"}}
        else:
            resp = handle_jsonrpc_message(msg)
        if resp is not None:
            sys.stdout.write(json.dumps(resp) + "\n")
            sys.stdout.flush()


if __name__ == "__main__":
    main()
