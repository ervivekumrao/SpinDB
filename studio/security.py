# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
"""Security, validation, escaping, and redaction helpers for SpinDB Web Studio."""

import json
import re
import urllib.parse

_SAFE_SQL_IDENT_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_$]*$")
_SAFE_CONTAINER_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$")
_SAFE_VERSION_TAG_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")
_SAFE_FILENAME_RE = re.compile(r"[^A-Za-z0-9._-]+")
_ALLOWED_DRIVER_HOSTS = {"repo1.maven.org", "jdbc.postgresql.org", "repo.maven.apache.org"}
_STUDIO_CSP = (
    "default-src 'self'; "
    "img-src 'self' data:; "
    "style-src 'self' 'unsafe-inline'; "
    "script-src 'self' 'unsafe-inline'; "
    "connect-src 'self'; "
    "object-src 'none'; "
    "base-uri 'self'; "
    "frame-ancestors 'none'"
)


def _validate_sql_ident(value, label="identifier"):
    if not value or not isinstance(value, str) or len(value) > 128 or not _SAFE_SQL_IDENT_RE.match(value):
        raise ValueError(f"Invalid SQL {label}: '{value}'")
    return value


def _validate_container_name(value):
    if not value or not isinstance(value, str) or not _SAFE_CONTAINER_NAME_RE.match(value):
        raise ValueError("Invalid container name.")
    return value


def _validate_version_tag(value):
    if not value or not isinstance(value, str) or not _SAFE_VERSION_TAG_RE.match(value):
        raise ValueError("Invalid version tag.")
    return value


def _validate_port(value):
    if value is None or value == "":
        return ""
    s = str(value).strip()
    if not s.isdigit():
        raise ValueError("Port must be a numeric value between 1 and 65535.")
    num = int(s)
    if num < 1 or num > 65535:
        raise ValueError("Port must be between 1 and 65535.")
    return str(num)


def _sanitize_header_filename(value, fallback="spindb_dump.sql"):
    cleaned = _SAFE_FILENAME_RE.sub("_", str(value or "")).strip("._")
    return cleaned[:128] if cleaned else fallback


def _json_for_script(value):
    """Serializes JSON safely for embedding inside an HTML <script> element."""
    raw = json.dumps(value)
    return (
        raw.replace("<", "\\u003c")
        .replace(">", "\\u003e")
        .replace("&", "\\u0026")
        .replace("\u2028", "\\u2028")
        .replace("\u2029", "\\u2029")
    )


def _redact_jdbc_url(url, password):
    if not url:
        return url
    if password:
        return url.replace(f":{password}@", ":***@").replace(f"password={password}", "password=***")
    return url


def _redact_container(container):
    """Returns a copy of container metadata without plaintext credentials."""
    copy = dict(container)
    pw = copy.get("password", "")
    copy["hasPassword"] = bool(pw)
    copy["password"] = ""
    copy["jdbcUrl"] = _redact_jdbc_url(copy.get("jdbcUrl", ""), pw)
    return copy


def _sql_escape_str(value):
    if value is None:
        return "NULL"
    s = str(value).replace("\x00", "").replace("'", "''")
    return f"'{s}'"


_SQL_COMMENT_LINE_RE = re.compile(r"--[^\n]*")
_SQL_COMMENT_BLOCK_RE = re.compile(r"/\*.*?\*/", re.S)
_SQL_STRING_LIT_RE = re.compile(r"'(?:''|[^'])*'")
_DESTRUCTIVE_SQL_RE = re.compile(
    r"\b(DROP|TRUNCATE|ALTER|DELETE|UPDATE|INSERT|CREATE|GRANT|REVOKE|MERGE|REPLACE|FLUSHALL|FLUSHDB|DEL)\b",
    re.I,
)


def detect_destructive_sql(query):
    """Detects mutating or destructive SQL/Redis statements for Read-Only Safe Mode."""
    if not query or not isinstance(query, str):
        return False, ""
    stripped = _SQL_COMMENT_BLOCK_RE.sub(" ", query)
    stripped = _SQL_COMMENT_LINE_RE.sub(" ", stripped)
    stripped = _SQL_STRING_LIT_RE.sub("''", stripped)
    match = _DESTRUCTIVE_SQL_RE.search(stripped)
    if match:
        keyword = match.group(1).upper()
        return True, f"Statement contains mutating keyword '{keyword}'."
    return False, ""


def _is_allowed_origin(origin, server_port):
    if not origin:
        return True
    try:
        parsed = urllib.parse.urlparse(origin)
        if parsed.scheme not in ("http", "https"):
            return False
        if parsed.hostname not in ("127.0.0.1", "localhost", "::1"):
            return False
        if parsed.port is not None and server_port and parsed.port != server_port:
            return False
        return True
    except Exception:
        return False
