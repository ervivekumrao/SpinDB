#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
"""Optional Playwright E2E smoke test for SpinDB Web Studio.

Run with:
  pip install playwright && playwright install chromium
  python3 tests/e2e/studio_playwright_smoke.py
"""

import socket
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parents[2]


def _pick_port():
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def _wait_ready(url, timeout=8.0):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            with urllib.request.urlopen(url, timeout=2) as r:
                if r.status == 200:
                    return True
        except Exception:
            time.sleep(0.15)
    return False


def main():
    try:
        from playwright.sync_api import sync_playwright
    except ImportError:
        print("[SKIP] playwright not installed; skipping browser E2E smoke test.")
        return 0

    port = _pick_port()
    proc = subprocess.Popen(
        [sys.executable, str(PROJECT_ROOT / "studio" / "server.py"), "--port", str(port)],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
    )
    url = f"http://127.0.0.1:{port}"
    try:
        if not _wait_ready(f"{url}/api/drivers"):
            raise RuntimeError("SpinDB Web Studio did not become ready in time")

        with sync_playwright() as p:
            browser = p.chromium.launch()
            page = browser.new_page()
            console_errors = []
            page.on("pageerror", lambda err: console_errors.append(str(err)))
            page.goto(url, wait_until="networkidle", timeout=15000)
            title = page.title()
            assert "SpinDB Web Studio" in title, f"Unexpected page title: {title!r}"
            assert page.locator("#safe-mode-toggle").count() == 1, "Missing Safe Mode toggle"
            assert not console_errors, f"Console page errors: {console_errors}"
            browser.close()
        print("[PASS] SpinDB Web Studio Playwright E2E smoke test passed.")
        return 0
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()


if __name__ == "__main__":
    raise SystemExit(main())
