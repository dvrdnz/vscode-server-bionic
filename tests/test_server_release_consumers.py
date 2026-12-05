"""Runtime selection contracts for release-bound Bionic policy consumers."""

import copy
import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CI = ROOT / "ci"
sys.path.insert(0, str(CI))

from bionic_extension_exclusions import load_manifest as load_exclusions_manifest  # noqa: E402
from server_release_catalog import load_complete_releases, load_selected_release  # noqa: E402

_spec = importlib.util.spec_from_file_location("native_artifact_policy", CI / "native-artifact-policy.py")
native_artifact_policy = importlib.util.module_from_spec(_spec)
assert _spec.loader is not None
_spec.loader.exec_module(native_artifact_policy)


class ServerReleaseConsumerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.catalog_path = ROOT / "runtime/manifest/server-releases.json"
        cls.catalog = json.loads(cls.catalog_path.read_text())
        cls.native_policy_path = ROOT / "runtime/manifest/native-artifacts.json"
        cls.exclusions_path = ROOT / "runtime/manifest/bionic-extension-exclusions.json"

    def test_default_release_is_selected_from_catalog(self):
        release = load_selected_release(catalog_path=self.catalog_path)
        self.assertEqual(release["version"], "1.148.0")
        self.assertEqual(release["commit"], "661626d0e72f97806550790a98fb87116c9db825")

    def test_release_catalog_cli_emits_default_release_identity_and_manifests(self):
        result = subprocess.run(
            [sys.executable, str(CI / "server_release_catalog.py"), "--catalog", str(self.catalog_path)],
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout.splitlines(),
            [
                "1.148.0",
                "661626d0e72f97806550790a98fb87116c9db825",
                self.catalog["releases"][0]["archive_sha256"],
                "verified",
                "runtime/manifest/patches.json",
                "runtime/manifest/native-artifacts.json",
                "runtime/manifest/bionic-extension-exclusions.json",
            ],
        )

    def test_release_catalog_cli_emits_explicit_149_release_manifests(self):
        result = subprocess.run(
            [
                sys.executable,
                str(CI / "server_release_catalog.py"),
                "--catalog",
                str(self.catalog_path),
                "--version",
                "1.149.0",
            ],
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout.splitlines(),
            [
                "1.149.0",
                "fd90a6deb021003d28f232fd2199a70348aa3d28",
                self.catalog["releases"][1]["archive_sha256"],
                "verified",
                "runtime/manifest/releases/1.149.0/patches.json",
                "runtime/manifest/releases/1.149.0/native-artifacts.json",
                "runtime/manifest/releases/1.149.0/bionic-extension-exclusions.json",
            ],
        )

    def test_release_catalog_cli_emits_all_complete_release_trees(self):
        result = subprocess.run(
            [sys.executable, str(CI / "server_release_catalog.py"), "--catalog", str(self.catalog_path), "--all-complete"],
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        rows = [line.split("\t") for line in result.stdout.splitlines()]
        self.assertEqual([row[0] for row in rows], ["1.148.0", "1.149.0"])
        self.assertEqual([row[1] for row in rows], [item["commit"] for item in self.catalog["releases"]])
        self.assertEqual([row[7] for row in rows], ["true", "false"])

    def test_release_catalog_cli_emits_highest_complete_bundle_version(self):
        result = subprocess.run(
            [sys.executable, str(CI / "server_release_catalog.py"), "--catalog", str(self.catalog_path), "--bundle-version"],
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "1.149.0")

    def test_load_complete_releases_returns_all_and_only_complete_entries(self):
        releases = load_complete_releases(self.catalog_path)
        self.assertEqual([release["version"] for release in releases], ["1.148.0", "1.149.0"])
        with tempfile.TemporaryDirectory() as directory:
            catalog = self.pending_catalog(Path(directory) / "server-releases.json")
            releases = load_complete_releases(catalog)
        self.assertEqual([release["version"] for release in releases], ["1.148.0"])

    def test_release_catalog_cli_refuses_pending_release(self):
        with tempfile.TemporaryDirectory() as directory:
            catalog = self.pending_catalog(Path(directory) / "server-releases.json")
            result = subprocess.run(
                [
                    sys.executable,
                    str(CI / "server_release_catalog.py"),
                    "--catalog",
                    str(catalog),
                    "--version",
                    "1.149.0",
                ],
                text=True,
                capture_output=True,
                check=False,
            )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("release 1.149.0 is pending", result.stderr)
        self.assertEqual(result.stdout, "")

    def test_assembly_and_packaging_resolve_release_bound_manifests(self):
        assembly = (ROOT / "ci/assemble-termux-runtime.sh").read_text()
        packaging = (ROOT / "packaging/build-deb.sh").read_text()
        for source in (assembly, packaging):
            self.assertIn('ci/server_release_catalog.py', source)
            self.assertIn('SERVER_RELEASE_VERSION', source)
            self.assertIn('--release-version "$release_version"', source)
        self.assertIn('PATCHES_MANIFEST="$ROOT/${SERVER_RELEASE_FIELDS[4]}"', assembly)
        self.assertIn('NATIVE_ARTIFACTS_MANIFEST="$ROOT/${SERVER_RELEASE_FIELDS[5]}"', assembly)
        self.assertIn('EXTENSION_EXCLUSIONS_MANIFEST="$ROOT/${SERVER_RELEASE_FIELDS[6]}"', assembly)
        self.assertNotIn('"$ROOT/runtime/manifest/patches.json"', assembly)
        self.assertNotIn('"$ROOT/runtime/manifest/native-artifacts.json"', assembly)
        self.assertNotIn('"$ROOT/runtime/manifest/bionic-extension-exclusions.json"', assembly)

    def test_assembly_builds_addons_once_and_copies_into_every_commit_tree(self):
        assembly = (ROOT / "ci/assemble-termux-runtime.sh").read_text()
        self.assertIn('target="$PAYLOAD/shared-addons/$artifact"', assembly)
        self.assertIn('KERBEROS_ADDON="$PAYLOAD/shared-addons/node_modules/kerberos/build/Release/kerberos.node"', assembly)
        self.assertIn('"$PAYLOAD/shared-addons/node_modules/vsda/build/Release/vsda.node"', assembly)
        self.assertIn('for server_root in "${SERVER_ROOTS[@]}"; do', assembly)
        self.assertIn('server_root="$PAYLOAD/.vscode-server/bin/$release_commit"', assembly)
        self.assertIn('source.read_bytes() != target.read_bytes()', assembly)
        self.assertIn('--server-root "$PAYLOAD/.vscode-server/bin/$release_commit"', assembly)
        self.assertIn('--all-complete', assembly)
        self.assertIn('--bundle-version', assembly)
        self.assertIn('ci/verify-server-abi.py', assembly)

    def test_packaging_checks_every_server_native_build_target_against_shared_runtime(self):
        packaging = (ROOT / "packaging/build-deb.sh").read_text()
        self.assertIn("server_package=json.loads((server/'package.json').read_text())", packaging)
        self.assertIn("native_build.get('runtime')!='node'", packaging)
        self.assertIn("native_build.get('target')!=expected_node_target", packaging)
        self.assertIn("expected_node_target=runtime_doc['runtime']['version']", packaging)

    def test_packaging_contains_every_complete_commit_tree_and_uses_one_runtime(self):
        packaging = (ROOT / "packaging/build-deb.sh").read_text()
        wrapper = (ROOT / "packaging/termux/code-server-bionic").read_text()
        postinst = (ROOT / "packaging/termux/postinst").read_text()
        self.assertIn('cp -a "$PAYLOAD/.vscode-server/bin/." "$SERVER_BIN_ROOT/"', packaging)
        self.assertIn('cp -a "$PAYLOAD/runtime/." "$INSTALLROOT/runtime/"', packaging)
        self.assertIn('for line in "${SERVER_RELEASE_LINES[@]}"; do', packaging)
        self.assertIn('VSCODE_SERVER_COMMIT', wrapper)
        self.assertIn('@SERVER_COMMITS@', wrapper)
        self.assertIn('for COMMIT in $SERVER_COMMITS', postinst)

    def test_native_policy_accepts_commit_nested_relative_node_symlink(self):
        with tempfile.TemporaryDirectory() as directory:
            payload = Path(directory) / "payload"
            server = payload / ".vscode-server/bin/commit-a"
            runtime_node = payload / "runtime/bin/node"
            runtime_node.parent.mkdir(parents=True)
            runtime_node.write_bytes(b"node")
            server.mkdir(parents=True)
            (server / "node").symlink_to("../../../runtime/bin/node")
            self.assertEqual(
                native_artifact_policy.os.path.relpath(runtime_node, server),
                "../../../runtime/bin/node",
            )

    def test_explicit_manifest_complete_release_is_selected_while_native_release_gate_is_closed(self):
        selected = load_selected_release("1.149.0", self.catalog_path)
        self.assertEqual(selected["version"], "1.149.0")
        self.assertEqual(selected["commit"], "fd90a6deb021003d28f232fd2199a70348aa3d28")
        native = json.loads(
            (ROOT / selected["manifests"]["native_artifacts"]).read_text()
        )
        self.assertFalse(native["release_ready"])

    def pending_catalog(self, path: Path) -> Path:
        catalog = copy.deepcopy(self.catalog)
        release = next(item for item in catalog["releases"] if item["version"] == "1.149.0")
        release["manifest_status"] = "pending"
        path.write_text(json.dumps(catalog))
        return path

    def test_explicit_pending_release_is_refused(self):
        with tempfile.TemporaryDirectory() as directory:
            path = self.pending_catalog(Path(directory) / "server-releases.json")
            with self.assertRaisesRegex(SystemExit, "release 1.149.0 is pending"):
                load_selected_release("1.149.0", path)

    def test_unknown_release_is_refused(self):
        with self.assertRaisesRegex(SystemExit, "unknown release version"):
            load_selected_release("1.150.0", self.catalog_path)

    def test_extension_manifest_identity_uses_selected_release(self):
        release = copy.deepcopy(self.catalog["releases"][1])
        release["manifest_status"] = "complete"
        manifest = json.loads(self.exclusions_path.read_text())
        manifest["upstream"] = {"version": release["version"], "commit": release["commit"]}
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "exclusions.json"
            path.write_text(json.dumps(manifest))
            loaded = load_exclusions_manifest(path, release)
        self.assertEqual(loaded["upstream"]["version"], "1.149.0")

    def test_extension_manifest_rejects_identity_from_another_release(self):
        release = copy.deepcopy(self.catalog["releases"][1])
        release["manifest_status"] = "complete"
        with self.assertRaisesRegex(SystemExit, "does not match selected server release 1.149.0"):
            load_exclusions_manifest(self.exclusions_path, release)

    def test_native_policy_identity_uses_selected_release(self):
        release = copy.deepcopy(self.catalog["releases"][1])
        release["manifest_status"] = "complete"
        policy = json.loads(self.native_policy_path.read_text())
        policy["upstream"] = {"version": release["version"], "commit": release["commit"]}
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "native-artifacts.json"
            path.write_text(json.dumps(policy))
            loaded, entries = native_artifact_policy.load_policy(path, release)
        self.assertEqual(loaded["upstream"]["version"], "1.149.0")
        self.assertTrue(entries)

    def test_native_policy_rejects_identity_from_another_release(self):
        release = copy.deepcopy(self.catalog["releases"][1])
        release["manifest_status"] = "complete"
        with self.assertRaisesRegex(SystemExit, "does not match selected server release 1.149.0"):
            native_artifact_policy.load_policy(self.native_policy_path, release)

    def test_extension_cli_uses_catalog_default_manifest(self):
        with tempfile.TemporaryDirectory() as directory:
            result = subprocess.run(
                [
                    sys.executable,
                    str(CI / "bionic-extension-exclusions.py"),
                    directory,
                    "--verify",
                ],
                text=True,
                capture_output=True,
                check=False,
            )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("PASS: Bionic extension exclusion verified", result.stdout)

    def test_extension_cli_refuses_pending_release_before_touching_server(self):
        with tempfile.TemporaryDirectory() as directory:
            catalog = self.pending_catalog(Path(directory) / "server-releases.json")
            result = subprocess.run(
                [
                    sys.executable,
                    str(CI / "bionic-extension-exclusions.py"),
                    str(Path("/does/not/exist")),
                    "--release-version",
                    "1.149.0",
                    "--release-catalog",
                    str(catalog),
                    "--verify",
                ],
                text=True,
                capture_output=True,
                check=False,
            )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("release 1.149.0 is pending", result.stderr)

    def test_native_policy_cli_refuses_pending_release_before_touching_server(self):
        with tempfile.TemporaryDirectory() as directory:
            catalog = self.pending_catalog(Path(directory) / "server-releases.json")
            result = subprocess.run(
                [
                    sys.executable,
                    str(CI / "native-artifact-policy.py"),
                    str(Path("/does/not/exist")),
                    "--release-version",
                    "1.149.0",
                    "--release-catalog",
                    str(catalog),
                    "--verify-final",
                ],
                text=True,
                capture_output=True,
                check=False,
            )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("release 1.149.0 is pending", result.stderr)

    def test_native_policy_checks_upstream_hash_before_removing_artifact(self):
        release = copy.deepcopy(self.catalog["releases"][0])
        release["manifest_status"] = "complete"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "server"
            root.mkdir()
            target = root / "remove-me"
            header = bytearray(64)
            header[:4] = b"\x7fELF"
            header[4] = 2
            header[5] = 1
            import struct
            struct.pack_into("<H", header, 18, 183)
            target.write_bytes(header)
            policy = {
                "schema_version": 1,
                "upstream": {"version": release["version"], "commit": release["commit"]},
                "release_ready": False,
                "release_gate": {
                    "blocking_dispositions": ["unresolved", "conditional"],
                    "unknown_artifacts_block": True,
                },
                "artifacts": [{
                    "path": "remove-me", "format": "elf", "arch": "aarch64",
                    "abi": "glibc", "disposition": "remove", "consumer": "fixture",
                    "evidence": "fixture", "upstream_sha256": "0" * 64,
                }],
            }
            policy_path = Path(directory) / "policy.json"
            policy_path.write_text(json.dumps(policy))
            with self.assertRaisesRegex(SystemExit, "upstream artifact digest mismatch"):
                native_artifact_policy.run(
                    root, policy_path, release, True, True, False, False, root, None
                )
            self.assertTrue(target.exists(), "mismatched upstream artifact must not be removed")


    def test_native_final_verification_accepts_shared_addon_copy_and_rejects_drift(self):
        import hashlib
        import struct

        release = copy.deepcopy(self.catalog["releases"][0])
        release["manifest_status"] = "complete"
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            server = base / "server"
            shared = base / "shared-addons"
            rel = Path("node_modules/example-addon/build/Release/example.node")
            server_target = server / rel
            shared_source = shared / rel
            server_target.parent.mkdir(parents=True)
            shared_source.parent.mkdir(parents=True)

            header = bytearray(64)
            header[:4] = b"\x7fELF"
            header[4] = 2
            header[5] = 1
            struct.pack_into("<H", header, 18, 183)
            bionic_bytes = bytes(header) + b"BIONIC-SHARED-ADDON"
            upstream_hash = hashlib.sha256(b"UPSTREAM-GLIBC-ADDON").hexdigest()
            shared_source.write_bytes(bionic_bytes)
            server_target.write_bytes(bionic_bytes)
            policy = {
                "schema_version": 1,
                "upstream": {"version": release["version"], "commit": release["commit"]},
                "release_ready": False,
                "release_gate": {
                    "blocking_dispositions": ["unresolved", "conditional"],
                    "unknown_artifacts_block": True,
                },
                "artifacts": [{
                    "path": rel.as_posix(),
                    "format": "elf",
                    "arch": "aarch64",
                    "abi": "bionic",
                    "disposition": "replace",
                    "replacement": {
                        "path": "shared-addons/" + rel.as_posix(),
                        "upstream_sha256": upstream_hash,
                    },
                    "consumer": "fixture",
                    "evidence": "shared output fixture",
                }],
            }
            policy_path = base / "policy.json"
            policy_path.write_text(json.dumps(policy))
            _, entries = native_artifact_policy.load_policy(policy_path, release)

            native_artifact_policy.verify_final_payload(server, entries, base, [])

            server_target.write_bytes(bytes(header) + b"DRIFTED-ADDON")
            with self.assertRaisesRegex(
                SystemExit, "final server artifact differs from its declared replacement source"
            ):
                native_artifact_policy.verify_final_payload(server, entries, base, [])

    def test_release_149_extension_pin_checks_version_and_package_bytes(self):
        release = copy.deepcopy(self.catalog["releases"][1])
        release["manifest_status"] = "complete"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "server"
            extension = root / "extensions/copilot"
            extension.mkdir(parents=True)
            package_bytes = b'{"publisher":"GitHub","name":"copilot-chat","version":"0.77.0"}\n'
            (extension / "package.json").write_bytes(package_bytes)
            import hashlib
            manifest = {
                "schema_version": 1,
                "profile": "termux-bionic-aarch64",
                "upstream": {"version": release["version"], "commit": release["commit"]},
                "exclusions": [{
                    "extension_id": "GitHub.copilot-chat", "publisher": "GitHub",
                    "name": "copilot-chat", "path": "extensions/copilot", "action": "remove",
                    "reason": "Pinned extension fixture for release validation.",
                    "version": "0.77.0",
                    "package_json_sha256": hashlib.sha256(package_bytes).hexdigest(),
                }],
            }
            manifest_path = Path(directory) / "exclusions.json"
            manifest_path.write_text(json.dumps(manifest))
            loaded = load_exclusions_manifest(manifest_path, release)
            from bionic_extension_exclusions import verify_identity
            verify_identity(extension, loaded["exclusions"][0])
            (extension / "package.json").write_text(
                '{"publisher":"GitHub","name":"copilot-chat","version":"0.77.1"}\n'
            )
            with self.assertRaisesRegex(SystemExit, "extension version mismatch|package.json digest mismatch"):
                verify_identity(extension, loaded["exclusions"][0])


if __name__ == "__main__":
    unittest.main()
