"""Fail-closed compatibility checks for shared Node ABI across server trees."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "ci/verify-server-abi.py"
VERSION = "1.149.0"
COMMIT = "fd90a6deb021003d28f232fd2199a70348aa3d28"
NODE_TARGET = "24.22.3"


class ServerNativeAbiTests(unittest.TestCase):
    def make_server(self, directory: Path, *, runtime: str = "node", target: str = NODE_TARGET,
                    version: str = VERSION, commit: str = COMMIT) -> Path:
        directory.mkdir(parents=True, exist_ok=True)
        (directory / "product.json").write_text(json.dumps({"version": version, "commit": commit}))
        (directory / "package.json").write_text(json.dumps({
            "nativeBuild": {"runtime": runtime, "target": target}
        }))
        return directory

    def run_check(self, server: Path):
        return subprocess.run(
            [
                sys.executable, str(SCRIPT), "--server-root", str(server),
                "--version", VERSION, "--commit", COMMIT, "--node-target", NODE_TARGET,
            ],
            text=True,
            capture_output=True,
            check=False,
        )

    def test_matching_server_node_target_is_accepted(self):
        with tempfile.TemporaryDirectory() as directory:
            server = self.make_server(Path(directory) / "server")
            result = self.run_check(server)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("SERVER_NATIVE_ABI_VERIFIED", result.stdout)

    def test_different_node_target_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            server = self.make_server(Path(directory) / "server", target="22.15.0")
            result = self.run_check(server)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("shared runtime is node/24.22.3", result.stderr)

    def test_non_node_native_build_runtime_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            server = self.make_server(Path(directory) / "server", runtime="electron")
            result = self.run_check(server)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("shared runtime is node/24.22.3", result.stderr)

    def test_mismatched_server_commit_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            server = self.make_server(Path(directory) / "server", commit="0" * 40)
            result = self.run_check(server)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("server identity mismatch", result.stderr)

    def test_missing_native_build_metadata_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            server = self.make_server(Path(directory) / "server")
            (server / "package.json").write_text("{}")
            result = self.run_check(server)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("nativeBuild metadata is missing", result.stderr)


if __name__ == "__main__":
    unittest.main()
