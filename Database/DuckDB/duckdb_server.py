#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
"""Lightweight DuckDB HTTP SQL Server for SpinDB."""

import json
import os
import signal
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from socketserver import ThreadingMixIn

import duckdb

PORT = int(os.environ.get("DUCKDB_PORT", "8088"))
DB_PATH = os.environ.get("DUCKDB_PATH", "/data/spindb.duckdb")
INIT_SQL = os.environ.get("DUCKDB_INIT_SQL", "/setupDB.sql")
MAX_BODY_BYTES = int(os.environ.get("DUCKDB_MAX_BODY_BYTES", "1048576"))

Path(DB_PATH).parent.mkdir(parents=True, exist_ok=True)
_DB_LOCK = threading.RLock()
_CONN = duckdb.connect(DB_PATH)


def _init_database():
    init_path = Path(INIT_SQL)
    if init_path.is_file():
        sql_text = init_path.read_text(encoding="utf-8", errors="ignore").strip()
        if sql_text:
            with _DB_LOCK:
                _CONN.execute(sql_text)


class ThreadedHTTPServer(ThreadingMixIn, HTTPServer):
    allow_reuse_address = True
    daemon_threads = True


class DuckDBHandler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        return

    def _send_json(self, status, payload):
        body = json.dumps(payload, default=str).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path in ("/", "/health"):
            self._send_json(200, {
                "status": "ok",
                "engine": "duckdb",
                "version": duckdb.__version__,
                "database": DB_PATH,
                "dataDir": str(Path(DB_PATH).parent),
            })
            return
        self._send_json(404, {"status": "error", "message": "Not found"})

    def do_POST(self):
        if self.path != "/query":
            self._send_json(404, {"status": "error", "message": "Not found"})
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self._send_json(400, {"status": "error", "message": "Invalid Content-Length"})
            return
        if length < 0 or length > MAX_BODY_BYTES:
            self._send_json(400, {"status": "error", "message": "Invalid request body size"})
            return
        try:
            payload = json.loads(self.rfile.read(length).decode("utf-8"))
        except (json.JSONDecodeError, UnicodeDecodeError):
            self._send_json(400, {"status": "error", "message": "Invalid JSON body"})
            return
        query = (payload.get("query") or "").strip() if isinstance(payload, dict) else ""
        if not query:
            self._send_json(400, {"status": "error", "message": "Missing query"})
            return
        try:
            with _DB_LOCK:
                rel = _CONN.execute(query)
                if rel.description:
                    columns = [col[0] for col in rel.description]
                    rows = [list(r) for r in rel.fetchall()]
                else:
                    columns = ["Result"]
                    rows = [["Query executed successfully."]]
            self._send_json(200, {
                "status": "ok",
                "columns": columns,
                "rows": rows,
                "rowCount": len(rows),
            })
        except Exception as exc:
            self._send_json(400, {"status": "error", "message": str(exc)})


if __name__ == "__main__":
    _init_database()
    server = ThreadedHTTPServer(("0.0.0.0", PORT), DuckDBHandler)
    _stopping = threading.Event()

    def _handle_sigterm(signum, frame):
        if not _stopping.is_set():
            _stopping.set()
            threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, _handle_sigterm)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
        _CONN.close()
