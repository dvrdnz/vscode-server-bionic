import hashlib
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

MODULE_PATH = Path(__file__).parents[1] / "tools" / "apply_patches.py"
spec = importlib.util.spec_from_file_location("apply_patches", MODULE_PATH)
apply_patches = importlib.util.module_from_spec(spec)
spec.loader.exec_module(apply_patches)


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


class ApplyPatchesTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.server = self.root / "server"
        self.patch_dir = self.root / "dependencies" / "patches"
        self.server.mkdir()
        self.patch_dir.mkdir(parents=True)
        (self.root / "runtime" / "manifest").mkdir(parents=True)
        self.source = b'prefix "DEBUG","NODE_OPTIONS","VSCODE_NODE_OPTIONS" suffix'
        self.result = b'prefix "DEBUG","VSCODE_NODE_OPTIONS" suffix'
        (self.server / "product.json").write_text(json.dumps({"version": "1.2.3", "commit": "abc123"}))
        (self.server / "bundle.js").write_bytes(self.source)
        descriptor = {
            "schema_version": 1,
            "id": "test-patch",
            "target": {"product": "VS Code Server", "version": "1.2.3", "commit": "abc123"},
            "target_file": "bundle.js",
            "operation": "exact_byte_replacement",
            "base_provenance": "test_fixture",
            "expected_source_sha256": digest(self.source),
            "expected_result_sha256": digest(self.result),
            "expected_occurrences": 1,
            "find": '"DEBUG","NODE_OPTIONS","VSCODE_NODE_OPTIONS"',
            "replace": '"DEBUG","VSCODE_NODE_OPTIONS"',
        }
        descriptor_bytes = json.dumps(descriptor).encode()
        (self.patch_dir / "test.json").write_bytes(descriptor_bytes)
        manifest = {
            "schema_version": 1,
            "patches": [{
                "id": "test-patch",
                "file": "dependencies/patches/test.json",
                "sha256": digest(descriptor_bytes),
                "target_commit": "abc123",
                "target_version": "1.2.3",
                "target_file": "bundle.js",
                "base_sha256": digest(self.source),
                "result_sha256": digest(self.result),
                "base_provenance": "test_fixture",
            }],
        }
        self.manifest = self.root / "runtime" / "manifest" / "patches.json"
        self.manifest.write_text(json.dumps(manifest))

    def tearDown(self):
        self.tmp.cleanup()

    def plan(self):
        return apply_patches.load_patch_plan(self.manifest, self.patch_dir, self.root)

    def test_exact_replacement_and_hash(self):
        outputs = apply_patches.build_outputs(self.server, self.plan())
        self.assertEqual(outputs[Path("bundle.js")], self.result)

    def test_occurrence_mismatch_fails(self):
        altered = self.source + self.source
        (self.server / "bundle.js").write_bytes(altered)
        descriptor_path = self.patch_dir / "test.json"
        descriptor = json.loads(descriptor_path.read_text())
        descriptor["expected_source_sha256"] = digest(altered)
        descriptor_bytes = json.dumps(descriptor).encode()
        descriptor_path.write_bytes(descriptor_bytes)
        self.manifest.write_text(json.dumps({
            "schema_version": 1,
            "patches": [{
                "id": "test-patch",
                "file": "dependencies/patches/test.json",
                "sha256": digest(descriptor_bytes),
                "target_commit": "abc123",
                "target_version": "1.2.3",
                "target_file": "bundle.js",
                "base_sha256": digest(altered),
                "result_sha256": digest(self.result),
                "base_provenance": "test_fixture",
            }],
        }))
        with self.assertRaisesRegex(apply_patches.PatchError, "occurrence mismatch"):
            apply_patches.build_outputs(self.server, self.plan())

    def test_wrong_commit_fails(self):
        (self.server / "product.json").write_text(json.dumps({"version": "1.2.3", "commit": "wrong"}))
        with self.assertRaisesRegex(apply_patches.PatchError, "identity mismatch"):
            apply_patches.verify_server_identity(self.server, self.plan())

    def test_already_patched_is_idempotent(self):
        (self.server / "bundle.js").write_bytes(self.result)
        outputs = apply_patches.build_outputs(self.server, self.plan())
        self.assertEqual(outputs[Path("bundle.js")], self.result)

    def test_staging_refuses_existing_destination(self):
        staging = self.root / "out"
        staging.mkdir()
        with self.assertRaisesRegex(apply_patches.PatchError, "already exists"):
            apply_patches.stage_atomically(staging, {Path("bundle.js"): self.result})

    def test_staging_does_not_modify_source(self):
        before = (self.server / "bundle.js").read_bytes()
        outputs = apply_patches.build_outputs(self.server, self.plan())
        staging = self.root / "stage"
        apply_patches.stage_atomically(staging, outputs)
        self.assertEqual((self.server / "bundle.js").read_bytes(), before)
        self.assertEqual((staging / "bundle.js").read_bytes(), self.result)


    def test_ordered_patch_chain_on_same_target(self):
        first = self.plan()[0]
        middle = b'prefix "DEBUG","VSCODE_NODE_OPTIONS" suffix'
        final = b'prefix "DEBUG","BIONIC_NODE_OPTIONS" suffix'
        second_find = b'"VSCODE_NODE_OPTIONS"'
        second_replace = b'"BIONIC_NODE_OPTIONS"'
        second = dict(first)
        second.update({
            "id": "test-patch-second",
            "source_hash": digest(middle),
            "result_hash": digest(final),
            "find": second_find,
            "replace": second_replace,
            "occurrences": 1,
        })
        plan = [first, second]
        outputs = apply_patches.build_outputs(self.server, plan)
        self.assertEqual(outputs[Path("bundle.js")], final)
        (self.server / "bundle.js").write_bytes(final)
        outputs_again = apply_patches.build_outputs(self.server, plan)
        self.assertEqual(outputs_again[Path("bundle.js")], final)

    def test_final_verification_uses_last_result_for_patch_chain(self):
        first = self.plan()[0]
        middle = b'prefix "DEBUG","VSCODE_NODE_OPTIONS" suffix'
        final = b'prefix "DEBUG","BIONIC_NODE_OPTIONS" suffix'
        second = dict(first)
        second.update({
            "id": "test-patch-second",
            "source_hash": digest(middle),
            "result_hash": digest(final),
            "find": b'"VSCODE_NODE_OPTIONS"',
            "replace": b'"BIONIC_NODE_OPTIONS"',
            "occurrences": 1,
        })
        (self.server / "bundle.js").write_bytes(final)
        apply_patches.verify_final_outputs(self.server, [first, second])
        (self.server / "bundle.js").write_bytes(middle)
        with self.assertRaisesRegex(apply_patches.PatchError, "final patched file hash mismatch"):
            apply_patches.verify_final_outputs(self.server, [first, second])

    def test_verify_final_cli_checks_completed_patch_output(self):
        (self.server / "bundle.js").write_bytes(self.result)
        result = apply_patches.main([
            "--server-root", str(self.server),
            "--manifest", str(self.manifest),
            "--patch-dir", str(self.patch_dir),
            "--repo-root", str(self.root),
            "--verify-final",
        ])
        self.assertEqual(result, 0)

    def test_final_verification_rejects_disconnected_patch_chain(self):
        first = self.plan()[0]
        second = dict(first)
        second.update({
            "id": "test-patch-second",
            "source_hash": digest(b"unrelated base"),
            "result_hash": digest(b"final"),
        })
        with self.assertRaisesRegex(apply_patches.PatchError, "broken patch chain"):
            apply_patches.verify_final_outputs(self.server, [first, second])

    def test_path_traversal_rejected(self):
        with self.assertRaisesRegex(apply_patches.PatchError, "safe relative path"):
            apply_patches.safe_relative_path("../outside", "test")

    def test_symlink_target_rejected(self):
        outside = self.root / "outside.js"
        outside.write_bytes(self.source)
        (self.server / "bundle.js").unlink()
        (self.server / "bundle.js").symlink_to(outside)
        with self.assertRaisesRegex(apply_patches.PatchError, "symlink component"):
            apply_patches.build_outputs(self.server, self.plan())


if __name__ == "__main__":
    unittest.main()
