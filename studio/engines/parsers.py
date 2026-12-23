# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
"""Reusable URL, tabular output, and foreign-key schema helpers."""

import csv
import io
import json
import re
import urllib.parse


def parse_jdbc_url(url):
    """Parses host, port, database, and query parameters from a JDBC or native URL."""
    clean = (url or "").strip()
    if not clean:
        return {}

    if clean.startswith("jdbc:"):
        clean = clean[5:]

    if clean.startswith("sqlserver://"):
        m = re.search(r"sqlserver://([^:;/]+)(?::(\d+))?(?:;databaseName=([^;]+))?", clean)
        if m:
            return {
                "engine": "mssql",
                "host": m.group(1),
                "port": m.group(2) or "1433",
                "database": m.group(3) or "mssql",
            }

    if "://" in clean:
        scheme, rest = clean.split("://", 1)
        parsed = urllib.parse.urlparse("scheme://" + rest)
        db = parsed.path.lstrip("/")
        if "?" in db:
            db = db.split("?")[0]
        return {
            "engine": scheme,
            "host": parsed.hostname or "127.0.0.1",
            "port": str(parsed.port) if parsed.port else "",
            "database": db,
            "user": parsed.username or "",
            "password": parsed.password or "",
            "query": parsed.query,
        }
    return {}


def parse_delimited_rows(text, delimiter=","):
    """Parses quoted CSV/TSV output into (columns, rows) safely."""
    raw = (text or "").strip()
    if not raw:
        return ["Result"], [["Query executed successfully."]]
    reader = csv.reader(io.StringIO(raw), delimiter=delimiter)
    parsed = [row for row in reader if row]
    if not parsed:
        return ["Result"], [["Query executed successfully."]]
    return parsed[0], parsed[1:]


def parse_json_lines(text):
    """Parses JSON-lines output (e.g., ClickHouse JSONEachRow) into (columns, rows)."""
    lines = [ln.strip() for ln in (text or "").splitlines() if ln.strip()]
    if not lines:
        return ["Result"], [["Query executed successfully."]]
    objs = []
    columns = []
    seen = set()
    for ln in lines:
        obj = json.loads(ln)
        if not isinstance(obj, dict):
            return ["value"], [[ln] for ln in lines]
        objs.append(obj)
        for k in obj:
            if k not in seen:
                seen.add(k)
                columns.append(k)
    rows = [[obj.get(col, "") for col in columns] for obj in objs]
    return columns, rows


def build_fk_graph_query(engine_name):
    """Returns a read-only SQL query yielding (from_table, from_column, to_table, to_column) edges."""
    eng = (engine_name or "").lower().strip()
    if eng in ("postgres", "pgvector", "postgis", "timescaledb", "cockroach"):
        return """
        SELECT
            tc.table_schema || '.' || tc.table_name AS from_table,
            kcu.column_name AS from_column,
            ccu.table_schema || '.' || ccu.table_name AS to_table,
            ccu.column_name AS to_column
        FROM information_schema.table_constraints AS tc
        JOIN information_schema.key_column_usage AS kcu
          ON tc.constraint_name = kcu.constraint_name AND tc.table_schema = kcu.table_schema
        JOIN information_schema.constraint_column_usage AS ccu
          ON ccu.constraint_name = tc.constraint_name AND ccu.table_schema = tc.table_schema
        WHERE tc.constraint_type = 'FOREIGN KEY'
        ORDER BY from_table, from_column;
        """
    if eng in ("mysql", "mariadb"):
        return """
        SELECT
            CONCAT(TABLE_SCHEMA, '.', TABLE_NAME) AS from_table,
            COLUMN_NAME AS from_column,
            CONCAT(REFERENCED_TABLE_SCHEMA, '.', REFERENCED_TABLE_NAME) AS to_table,
            REFERENCED_COLUMN_NAME AS to_column
        FROM INFORMATION_SCHEMA.KEY_COLUMN_USAGE
        WHERE REFERENCED_TABLE_NAME IS NOT NULL
        ORDER BY from_table, from_column;
        """
    if eng == "mssql":
        return """
        SELECT
            SCHEMA_NAME(tp.schema_id) + '.' + tp.name AS from_table,
            cp.name AS from_column,
            SCHEMA_NAME(tr.schema_id) + '.' + tr.name AS to_table,
            cr.name AS to_column
        FROM sys.foreign_keys fk
        JOIN sys.foreign_key_columns fkc ON fk.object_id = fkc.constraint_object_id
        JOIN sys.tables tp ON fkc.parent_object_id = tp.object_id
        JOIN sys.columns cp ON fkc.parent_object_id = cp.object_id AND fkc.parent_column_id = cp.column_id
        JOIN sys.tables tr ON fkc.referenced_object_id = tr.object_id
        JOIN sys.columns cr ON fkc.referenced_object_id = cr.object_id AND fkc.referenced_column_id = cr.column_id
        ORDER BY from_table, from_column;
        """
    if eng == "duckdb":
        return """
        SELECT
            table_schema || '.' || table_name AS from_table,
            column_name AS from_column,
            '' AS to_table,
            '' AS to_column
        FROM information_schema.key_column_usage
        WHERE 1 = 0;
        """
    return ""
