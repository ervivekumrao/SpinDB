# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
"""Architecture fitness tests enforcing catalog, Dockerfile, and Studio parity."""

import json
import re
import sys
import unittest
from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(PROJECT_ROOT / "studio"))

from driver_catalog import DRIVER_CATALOG  # noqa: E402


class TestCatalogParity(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        raw = (PROJECT_ROOT / "config" / "engine-catalog.json").read_text(encoding="utf-8")
        cls.engines = json.loads(raw)["engines"]

    def test_every_catalog_engine_has_valid_schema(self):
        self.assertGreaterEqual(len(self.engines), 16)
        for key, meta in self.engines.items():
            self.assertIsInstance(meta.get("defaultPort"), int, f"{key} defaultPort must be int")
            self.assertTrue(1 <= meta["defaultPort"] <= 65535, f"{key} defaultPort out of range")
            self.assertIsInstance(meta.get("aliases"), list, f"{key} aliases must be list")
            self.assertIn(key, meta["aliases"], f"{key} should include itself in aliases")
            self.assertTrue(meta.get("vendorDir"), f"{key} missing vendorDir")
            self.assertTrue(meta.get("baseImage"), f"{key} missing baseImage")

    def test_every_catalog_engine_has_dockerfile_with_matching_port(self):
        for key, meta in self.engines.items():
            dockerfile = PROJECT_ROOT / "Database" / meta["vendorDir"] / "Dockerfile"
            self.assertTrue(dockerfile.is_file(), f"Missing Dockerfile for {key}: {dockerfile}")
            content = dockerfile.read_text(encoding="utf-8")
            self.assertRegex(
                content,
                rf"(?m)^EXPOSE\s+{meta['defaultPort']}\b",
                f"{key} Dockerfile does not EXPOSE defaultPort {meta['defaultPort']}",
            )

    def test_every_catalog_engine_has_studio_driver_entry(self):
        for key in self.engines:
            self.assertIn(key, DRIVER_CATALOG, f"Engine '{key}' missing from studio/driver_catalog.py")
            sha = DRIVER_CATALOG[key].get("sha256", "")
            self.assertRegex(
                sha,
                r"^[0-9a-f]{64}$",
                f"Engine '{key}' driver entry missing valid pinned 64-char sha256",
            )

    def test_dockerfiles_obey_security_policies(self):
        for df in (PROJECT_ROOT / "Database").glob("*/Dockerfile"):
            content = df.read_text(encoding="utf-8")
            self.assertNotIn("0777", content, f"{df} contains insecure 0777 permission")
            self.assertNotRegex(content, r"ENTRYPOINT.*bash\s+-x", f"{df} uses secret-leaking bash -x")
            self.assertNotRegex(content, r"RUN\s+.*sed\s+-i.*PASSWORD", f"{df} runs build-time password sed")
            self.assertNotIn("--privileged", content, f"{df} uses --privileged")


if __name__ == "__main__":
    unittest.main()
