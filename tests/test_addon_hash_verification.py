"""Regression test for the native addon hash verification.

A pinned addon hash is only worth something when the build compares it with
the artifact it produced. The assembly printed the built hash but never
compared it with the manifest, so the pin would have been decorative: the
build would report a matching hash while shipping different bytes.

The bootstrap hash mode learns the hashes of the first build and may report a
pending hash. The release hash mode requires every addon to be pinned and
every built addon to match its pin exactly.
"""

from __future__ import annotations

import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TOOL = ROOT / "ci" / "verify-addon-hashes.py"


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


class AddonHashVerificationTest(unittest.TestCase):
    def setUp(self) -> None:
        self.workspace = Path(tempfile.mkdtemp())
        self.server = self.workspace / "server"
        self.addons = [
            {"name": "first", "artifact": "node_modules/first/build/Release/first.node"},
            {"name": "second", "artifact": "node_modules/second/build/Release/second.node"},
        ]
        self.contents = {"first": b"first-addon-bytes", "second": b"second-addon-bytes"}
        for addon in self.addons:
            path = self.server / addon["artifact"]
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(self.contents[addon["name"]])
        self.manifest = self.workspace / "addons.json"

    def write_manifest(self, pins: dict[str, str | None]) -> Path:
        document = {"schema_version": 1, "addons": []}
        for addon in self.addons:
            entry = dict(addon)
            entry["sha256"] = pins.get(addon["name"])
            document["addons"].append(entry)
        self.manifest.write_text(json.dumps(document), encoding="utf-8")
        return self.manifest

    def run_tool(self, pins: dict[str, str | None], mode: str) -> subprocess.CompletedProcess:
        manifest = self.write_manifest(pins)
        return subprocess.run(
            [
                sys.executable,
                str(TOOL),
                "--manifest",
                str(manifest),
                "--server-root",
                str(self.server),
                "--mode",
                mode,
            ],
            capture_output=True,
            text=True,
            check=False,
        )

    def test_bootstrap_mode_reports_pending_hashes(self) -> None:
        result = self.run_tool({"first": None, "second": None}, "bootstrap")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("ADDON_HASH_PENDING first", result.stdout)
        self.assertIn("ADDON_HASH_PENDING second", result.stdout)

    def test_bootstrap_mode_accepts_matching_pins(self) -> None:
        pins = {
            "first": sha256(self.contents["first"]),
            "second": sha256(self.contents["second"]),
        }
        result = self.run_tool(pins, "bootstrap")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("ADDON_HASHES_VERIFIED 2", result.stdout)

    def test_bootstrap_mode_rejects_a_mismatching_pin(self) -> None:
        pins = {"first": "a" * 64, "second": sha256(self.contents["second"])}
        result = self.run_tool(pins, "bootstrap")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("differ from the pinned manifest hashes", result.stderr)

    def test_candidate_mode_accepts_matching_pins(self) -> None:
        pins = {
            "first": sha256(self.contents["first"]),
            "second": sha256(self.contents["second"]),
        }
        result = self.run_tool(pins, "candidate")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("ADDON_HASHES_VERIFIED 2", result.stdout)

    def test_candidate_mode_rejects_pending_hashes(self) -> None:
        pins = {"first": sha256(self.contents["first"]), "second": None}
        result = self.run_tool(pins, "candidate")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("candidate build requires every native addon hash to be pinned", result.stderr)

    def test_release_mode_rejects_pending_hashes(self) -> None:
        pins = {"first": sha256(self.contents["first"]), "second": None}
        result = self.run_tool(pins, "release")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("requires every native addon hash to be pinned", result.stderr)

    def test_release_mode_accepts_matching_pins(self) -> None:
        pins = {
            "first": sha256(self.contents["first"]),
            "second": sha256(self.contents["second"]),
        }
        result = self.run_tool(pins, "release")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("ADDON_HASH_VERIFIED first", result.stdout)
        self.assertIn("ADDON_HASH_VERIFIED second", result.stdout)

    def test_release_mode_rejects_a_mismatching_pin(self) -> None:
        pins = {
            "first": sha256(self.contents["first"]),
            "second": "b" * 64,
        }
        result = self.run_tool(pins, "release")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("ADDON_HASH_MISMATCH second", result.stdout)
        self.assertIn("differ from the pinned manifest hashes", result.stderr)

    def test_missing_addon_is_rejected(self) -> None:
        (self.server / self.addons[1]["artifact"]).unlink()
        pins = {"first": sha256(self.contents["first"]), "second": None}
        result = self.run_tool(pins, "release")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("missing built addon: second", result.stderr)

    def test_invalid_pin_is_rejected(self) -> None:
        pins = {"first": "not-a-digest", "second": None}
        result = self.run_tool(pins, "bootstrap")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("must be a lowercase SHA-256 hex digest", result.stderr)


if __name__ == "__main__":
    unittest.main()
