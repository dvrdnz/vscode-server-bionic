"""The release gate cannot open from addon hashes alone."""

import copy
import json
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import validate_manifests  # noqa: E402


class ReleaseGateTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.policy = json.loads((ROOT / "runtime/manifest/native-artifacts.json").read_text())
        cls.addons = json.loads((ROOT / "runtime/manifest/addons.json").read_text())
        runtime = json.loads((ROOT / "runtime/manifest/runtime.json").read_text())
        catalog = json.loads((ROOT / "runtime/manifest/server-releases.json").read_text())
        releases = validate_manifests.validate_server_releases(
            catalog, runtime_version=runtime["runtime"]["version"]
        )
        cls.release = releases[catalog["default_release"]]

    def test_candidate_remains_blocked_with_pending_evidence(self):
        validate_manifests.validate_native_artifact_policy(
            copy.deepcopy(self.policy), copy.deepcopy(self.addons), self.release
        )

    def test_release_ready_rejected_if_any_evidence_gate_is_false(self):
        policy = copy.deepcopy(self.policy)
        policy["release_ready"] = True
        policy["release_gate"]["required_evidence"] = {
            key: True for key in policy["release_gate"]["required_evidence"]
        }
        policy["release_gate"]["required_evidence"]["kerberos_negotiate_challenge"] = False
        addons = copy.deepcopy(self.addons)
        for item in addons["addons"]:
            item["sha256"] = "a" * 64
        with self.assertRaisesRegex(ValueError, "addon hashes or required device/build evidence"):
            validate_manifests.validate_native_artifact_policy(policy, addons, self.release)

    def test_release_ready_rejected_while_addon_hash_is_pending(self):
        policy = copy.deepcopy(self.policy)
        policy["release_ready"] = True
        policy["release_gate"]["required_evidence"] = {
            key: True for key in policy["release_gate"]["required_evidence"]
        }
        addons = copy.deepcopy(self.addons)
        for item in addons["addons"]:
            item["sha256"] = "a" * 64
        addons["addons"][0]["sha256"] = None
        with self.assertRaisesRegex(ValueError, "addon hashes or required device/build evidence"):
            validate_manifests.validate_native_artifact_policy(policy, addons, self.release)

    def test_release_ready_requires_all_gates_and_pinned_hashes(self):
        policy = copy.deepcopy(self.policy)
        policy["release_ready"] = True
        policy["release_gate"]["required_evidence"] = {
            key: True for key in policy["release_gate"]["required_evidence"]
        }
        addons = copy.deepcopy(self.addons)
        for item in addons["addons"]:
            item["sha256"] = "a" * 64
        for artifact in policy["artifacts"]:
            if artifact.get("disposition") == "keep" and artifact.get("abi") == "unknown":
                artifact["abi"] = "bionic"
        validate_manifests.validate_native_artifact_policy(policy, addons, self.release)

    def test_pinned_gate_rejected_while_addon_hash_is_pending(self):
        policy = copy.deepcopy(self.policy)
        # The scenario is about the pin and the gate, not about the release
        # state of the shipped manifest.
        policy["release_ready"] = False
        policy["release_gate"]["required_evidence"]["native_addon_output_hashes_pinned"] = True
        addons = copy.deepcopy(self.addons)
        for item in addons["addons"]:
            item["sha256"] = "a" * 64
        addons["addons"][0]["sha256"] = None
        with self.assertRaisesRegex(ValueError, "native_addon_output_hashes_pinned cannot be true"):
            validate_manifests.validate_native_artifact_policy(policy, addons, self.release)

    def test_pinned_gate_required_once_every_addon_hash_is_pinned(self):
        policy = copy.deepcopy(self.policy)
        # The scenario is about the pin and the gate, not about the release
        # state of the shipped manifest.
        policy["release_ready"] = False
        policy["release_gate"]["required_evidence"]["native_addon_output_hashes_pinned"] = False
        addons = copy.deepcopy(self.addons)
        for item in addons["addons"]:
            item["sha256"] = "a" * 64
        with self.assertRaisesRegex(ValueError, "must be true once every addon output hash is pinned"):
            validate_manifests.validate_native_artifact_policy(policy, addons, self.release)

    def test_release_ready_rejected_while_kept_elf_abi_is_unknown(self):
        policy = copy.deepcopy(self.policy)
        policy["release_ready"] = True
        policy["release_gate"]["required_evidence"] = {
            key: True for key in policy["release_gate"]["required_evidence"]
        }
        addons = copy.deepcopy(self.addons)
        for item in addons["addons"]:
            item["sha256"] = "a" * 64
        # The scenario is constructed explicitly. It must not depend on the
        # shipped manifest still containing a kept artifact with an unknown
        # ABI; the manifest is expected to classify every kept artifact.
        for artifact in policy["artifacts"]:
            if artifact.get("disposition") == "keep":
                artifact["abi"] = "unknown"
                break
        with self.assertRaisesRegex(ValueError, "kept ELF ABI is unknown"):
            validate_manifests.validate_native_artifact_policy(policy, addons, self.release)


if __name__ == "__main__":
    unittest.main()
