# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
"""Unit tests for SpinDB Web Studio backend (studio/server.py)."""

import json
import sys
import threading
import unittest
import urllib.error
import urllib.request
from pathlib import Path
from unittest import mock

PROJECT_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(PROJECT_ROOT))
sys.path.insert(0, str(PROJECT_ROOT / "studio"))

import server as studio  # noqa: E402


class TestSecurityHelpers(unittest.TestCase):
    def test_json_for_script_escapes_breakout_sequences(self):
        encoded = studio._json_for_script("</script><script>alert(1)</script>\u2028\u2029&")
        self.assertNotIn("</script>", encoded)
        self.assertNotIn("<script>", encoded)
        self.assertIn("\\u003c", encoded)
        self.assertIn("\\u003e", encoded)
        self.assertIn("\\u0026", encoded)
        self.assertIn("\\u2028", encoded)
        self.assertIn("\\u2029", encoded)

    def test_redact_container_masks_password_and_jdbc_url(self):
        raw = {
            "name": "pg-5432",
            "password": "SuperSecretValue!",
            "jdbcUrl": "jdbc:postgresql://127.0.0.1:5432/pgdb?password=SuperSecretValue!",
            "user": "userid",
        }
        redacted = studio._redact_container(raw)
        self.assertEqual(redacted["password"], "")
        self.assertNotIn("SuperSecretValue!", redacted["jdbcUrl"])
        self.assertTrue(redacted["hasPassword"])
        self.assertEqual(raw["password"], "SuperSecretValue!")

    def test_sanitize_header_filename_strips_crlf_and_paths(self):
        cleaned = studio._sanitize_header_filename("../../evil\r\nSet-Cookie: a=b.sql")
        self.assertNotIn("\r", cleaned)
        self.assertNotIn("\n", cleaned)
        self.assertNotIn("/", cleaned)
        self.assertNotIn("..", cleaned)

    def test_validators(self):
        self.assertEqual(studio._validate_sql_ident("users_2026"), "users_2026")
        with self.assertRaises(ValueError):
            studio._validate_sql_ident("users; DROP TABLE x")
        self.assertEqual(studio._validate_container_name("pg-16_test.1"), "pg-16_test.1")
        with self.assertRaises(ValueError):
            studio._validate_container_name("-rf")
        self.assertEqual(studio._validate_version_tag("16.4-alpine"), "16.4-alpine")
        with self.assertRaises(ValueError):
            studio._validate_version_tag("--privileged")
        self.assertEqual(studio._validate_port("5432"), "5432")
        self.assertEqual(studio._validate_port(""), "")
        with self.assertRaises(ValueError):
            studio._validate_port("70000")

    def test_sql_escape_str_doubles_single_quotes(self):
        self.assertEqual(studio._sql_escape_str("O'Reilly"), "'O''Reilly'")


class TestParsersAndDataHelpers(unittest.TestCase):
    def test_parse_jdbc_url_postgres(self):
        parsed = studio.parse_jdbc_url("jdbc:postgresql://127.0.0.1:5439/appdb")
        self.assertEqual(parsed["host"], "127.0.0.1")
        self.assertEqual(parsed["port"], "5439")
        self.assertEqual(parsed["database"], "appdb")

    def test_clickhouse_get_table_structure_column_mapping(self):
        mock_res = {
            "status": "ok",
            "columns": ["name", "type", "default_type", "default_expression", "comment", "codec_expression", "ttl_expression"],
            "rows": [
                ["id", "UInt64", "", "", "", "", ""],
                ["email", "Nullable(String)", "DEFAULT", "''", "", "", ""],
            ],
        }
        with mock.patch.object(studio, "execute_database_query", return_value=mock_res):
            cols = studio.get_table_structure("clickhouse", "ch-test", "default", "users")
        self.assertEqual(len(cols), 2)
        self.assertEqual(cols[0]["column_name"], "id")
        self.assertEqual(cols[0]["data_type"], "UInt64")
        self.assertEqual(cols[0]["is_nullable"], "NO")
        self.assertEqual(cols[1]["column_name"], "email")
        self.assertEqual(cols[1]["is_nullable"], "YES")
        self.assertEqual(cols[1]["column_default"], "''")

    def test_import_table_data_uses_union_of_keys(self):
        captured = {}

        def _fake_exec(engine_name, container_name, sql, db_info=None):
            captured["sql"] = sql
            return {"status": "ok", "columns": [], "rows": []}

        payload = json.dumps([
            {"id": 1, "name": "Alice"},
            {"id": 2, "email": "bob@example.com"},
        ])
        with mock.patch.object(studio, "execute_database_query", side_effect=_fake_exec):
            res = studio.import_table_data("postgres", "pg-test", "public", "users", "json", payload)
        self.assertEqual(res["status"], "ok")
        self.assertIn('"id", "name", "email"', captured["sql"])
        self.assertIn("NULL, 'bob@example.com'", captured["sql"])

    def test_import_table_data_rejects_non_object_record(self):
        res = studio.import_table_data("postgres", "pg-test", "public", "users", "json", '[{"id":1}, "bad"]')
        self.assertEqual(res["status"], "error")


class TestContainerCache(unittest.TestCase):
    def setUp(self):
        studio.invalidate_containers_cache()

    def tearDown(self):
        studio.invalidate_containers_cache()

    def test_get_running_containers_caches_and_invalidates(self):
        fake_ps = mock.Mock(returncode=0, stdout="", stderr="")
        with mock.patch.object(studio.shutil, "which", side_effect=lambda rt: f"/usr/bin/{rt}" if rt == "docker" else None), \
             mock.patch.object(studio.subprocess, "run", return_value=fake_ps) as mock_run:
            first = studio.get_running_containers()
            second = studio.get_running_containers()
            self.assertEqual(first, [])
            self.assertEqual(second, [])
            self.assertEqual(mock_run.call_count, 1)

            studio.invalidate_containers_cache()
            studio.get_running_containers()
            self.assertEqual(mock_run.call_count, 2)


class TestStudioHttpAuthAndValidation(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.httpd = studio.ReusableHTTPServer(("127.0.0.1", 0), studio.SpinDBStudioHandler)
        cls.httpd.target_container = None
        cls.httpd.auth_token = "unit-test-token-123456"
        cls.port = cls.httpd.server_address[1]
        cls.thread = threading.Thread(target=cls.httpd.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.httpd.shutdown()
        cls.httpd.server_close()
        cls.thread.join(timeout=3)

    def _request(self, path, method="GET", body=None, headers=None):
        url = f"http://127.0.0.1:{self.port}{path}"
        req = urllib.request.Request(url, data=body, method=method, headers=headers or {})
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                return resp.status, dict(resp.headers), resp.read().decode("utf-8", errors="replace")
        except urllib.error.HTTPError as err:
            return err.code, dict(err.headers), err.read().decode("utf-8", errors="replace")

    def test_post_without_token_is_rejected(self):
        status, _, body = self._request(
            "/api/container-action",
            method="POST",
            body=b'{"action":"stop","name":"pg-test"}',
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(status, 403)
        self.assertIn("token", body.lower())

    def test_sensitive_get_endpoints_require_token(self):
        status_logs, _, _ = self._request("/api/container-logs?container=pg-test")
        self.assertEqual(status_logs, 403)

        status_dump, _, _ = self._request("/api/dump?container=pg-test")
        self.assertEqual(status_dump, 403)

    def test_invalid_json_returns_400(self):
        status, _, _ = self._request(
            "/api/container-action",
            method="POST",
            body=b"{not-json",
            headers={
                "Content-Type": "application/json",
                "X-SpinDB-Token": "unit-test-token-123456",
            },
        )
        self.assertEqual(status, 400)

    def test_get_containers_unauthenticated_redacts_secrets(self):
        sample = [{
            "id": "abc",
            "name": "pg-5432",
            "engine": "postgres",
            "password": "TopSecretPassword",
            "jdbcUrl": "jdbc:postgresql://127.0.0.1:5432/pgdb?password=TopSecretPassword",
        }]
        with mock.patch.object(studio, "get_running_containers", return_value=sample), \
             mock.patch.object(studio, "get_active_spin_jobs", return_value=[]):
            status, headers, body = self._request("/api/containers")
        self.assertEqual(status, 200)
        self.assertEqual(headers.get("X-Content-Type-Options"), "nosniff")
        data = json.loads(body)
        self.assertEqual(data["containers"][0]["password"], "")
        self.assertNotIn("TopSecretPassword", body)

    def test_static_assets_allowlisted_and_no_traversal(self):
        st_css, h_css, _ = self._request("/static/styles.css")
        self.assertEqual(st_css, 200)
        self.assertIn("text/css", h_css.get("Content-Type", ""))

        st_js, h_js, _ = self._request("/static/studio.js")
        self.assertEqual(st_js, 200)
        self.assertIn("javascript", h_js.get("Content-Type", ""))

        st_bad, _, _ = self._request("/static/../server.py")
        self.assertEqual(st_bad, 404)

    def test_detect_destructive_sql_and_readonly_query_block(self):
        self.assertFalse(studio.detect_destructive_sql("SELECT 'DROP TABLE users' AS note;")[0])
        self.assertFalse(studio.detect_destructive_sql("-- DELETE FROM x\nSELECT 1;")[0])
        self.assertTrue(studio.detect_destructive_sql("DROP TABLE users;")[0])
        self.assertTrue(studio.detect_destructive_sql("delete from orders where id = 1")[0])

        status, _, body = self._request(
            "/api/query",
            method="POST",
            body=json.dumps({
                "container": "pg-test",
                "engine": "postgres",
                "query": "DROP TABLE users;",
                "readOnly": True,
            }).encode("utf-8"),
            headers={
                "Content-Type": "application/json",
                "X-SpinDB-Token": "unit-test-token-123456",
            },
        )
        self.assertEqual(status, 403)
        self.assertIn("Safe Mode", body)


class TestEnginesAndMcpServer(unittest.TestCase):
    def test_parsers_delimited_and_json_lines(self):
        from studio.engines import build_fk_graph_query, parse_delimited_rows, parse_json_lines

        cols, rows = parse_delimited_rows('id,name\n1,"Alice, A."\n2,Bob\n')
        self.assertEqual(cols, ["id", "name"])
        self.assertEqual(rows, [["1", "Alice, A."], ["2", "Bob"]])

        jcols, jrows = parse_json_lines('{"a": 1, "b": "x"}\n{"a": 2, "c": true}\n')
        self.assertEqual(jcols, ["a", "b", "c"])
        self.assertEqual(jrows, [[1, "x", ""], [2, "", True]])

        self.assertIn("FOREIGN KEY", build_fk_graph_query("postgres"))
        self.assertIn("KEY_COLUMN_USAGE", build_fk_graph_query("mysql"))
        self.assertIn("sys.foreign_keys", build_fk_graph_query("mssql"))
        self.assertEqual(build_fk_graph_query("redis"), "")

    def test_er_diagram_endpoint(self):
        httpd = studio.ReusableHTTPServer(("127.0.0.1", 0), studio.SpinDBStudioHandler)
        httpd.target_container = None
        httpd.auth_token = "unit-test-token-123456"
        port = httpd.server_address[1]
        thread = threading.Thread(target=httpd.serve_forever, daemon=True)
        thread.start()
        try:
            sample_c = [{"name": "pg-er", "engine": "postgres", "password": "secret", "jdbcUrl": ""}]
            sample_t = [{"schema": "public", "name": "orders", "type": "BASE TABLE"}]
            sample_fk = {"status": "ok", "columns": ["from_table", "from_column", "to_table", "to_column"], "rows": [["public.orders", "user_id", "public.users", "id"]]}
            with mock.patch.object(studio, "get_running_containers", return_value=sample_c), \
                 mock.patch.object(studio, "get_schema_tables", return_value=sample_t), \
                 mock.patch.object(studio, "execute_database_query", return_value=sample_fk):
                with urllib.request.urlopen(f"http://127.0.0.1:{port}/api/er-diagram?container=pg-er&engine=postgres", timeout=5) as resp:
                    data = json.loads(resp.read().decode("utf-8"))
            self.assertEqual(data["status"], "ok")
            self.assertEqual(len(data["tables"]), 1)
            self.assertEqual(data["edges"][0]["toTable"], "public.users")
        finally:
            httpd.shutdown()
            httpd.server_close()
            thread.join(timeout=3)

    def test_mcp_server_handshake_and_readonly_guard(self):
        from studio import mcp_server

        init_resp = mcp_server.handle_jsonrpc_message({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}})
        self.assertEqual(init_resp["result"]["serverInfo"]["name"], "spindb-mcp")

        self.assertIsNone(mcp_server.handle_jsonrpc_message({"jsonrpc": "2.0", "method": "notifications/initialized"}))

        list_resp = mcp_server.handle_jsonrpc_message({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
        tool_names = [t["name"] for t in list_resp["result"]["tools"]]
        self.assertIn("spindb_query_readonly", tool_names)
        self.assertIn("spindb_er_diagram", tool_names)

        blocked_resp = mcp_server.handle_jsonrpc_message({
            "jsonrpc": "2.0",
            "id": 3,
            "method": "tools/call",
            "params": {"name": "spindb_query_readonly", "arguments": {"container": "pg-5432", "query": "DROP TABLE users;"}},
        })
        self.assertTrue(blocked_resp["result"]["isError"])
        self.assertIn("Read-only guard rejected", blocked_resp["result"]["content"][0]["text"])

        with mock.patch.object(mcp_server, "get_running_containers", return_value=[{"name": "pg-5432", "engine": "postgres", "password": "pw", "jdbcUrl": "jdbc:postgresql://127.0.0.1:5432/db?password=pw"}]):
            list_c = mcp_server.handle_jsonrpc_message({
                "jsonrpc": "2.0",
                "id": 4,
                "method": "tools/call",
                "params": {"name": "spindb_list_containers", "arguments": {}},
            })
        self.assertFalse(list_c["result"]["isError"])
        self.assertNotIn('"password": "pw"', list_c["result"]["content"][0]["text"])


if __name__ == "__main__":
    unittest.main()
