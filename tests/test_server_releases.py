"""Versioned server-release catalog and manifest identity contracts."""

import copy
import json
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import validate_manifests  # noqa: E402


class ServerReleaseCatalogTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.catalog = json.loads((ROOT / "runtime/manifest/server-releases.json").read_text())
        cls.runtime = json.loads((ROOT / "runtime/manifest/runtime.json").read_text())
        cls.patches = json.loads((ROOT / "runtime/manifest/patches.json").read_text())
        cls.exclusions = json.loads(
            (ROOT / "runtime/manifest/bionic-extension-exclusions.json").read_text()
        )
        cls.policy = json.loads((ROOT / "runtime/manifest/native-artifacts.json").read_text())
        cls.addons = json.loads((ROOT / "runtime/manifest/addons.json").read_text())

    def validate_catalog(self, catalog=None):
        return validate_manifests.validate_server_releases(
            copy.deepcopy(self.catalog if catalog is None else catalog),
            runtime_version=self.runtime["runtime"]["version"],
        )

    def test_catalog_declares_both_manifest_sets_complete_but_149_not_release_ready(self):
        releases = self.validate_catalog()
        self.assertEqual(set(releases), {"1.148.0", "1.149.0"})
        self.assertEqual(self.catalog["default_release"], "1.148.0")
        self.assertEqual(releases["1.148.0"]["manifest_status"], "complete")
        self.assertEqual(releases["1.149.0"]["manifest_status"], "complete")
        self.assertEqual(releases["1.148.0"]["node_target"], "24.22.3")
        self.assertEqual(releases["1.149.0"]["node_target"], "24.22.3")
        self.assertEqual(releases["1.148.0"]["archive_sha256_status"], "verified")
        self.assertEqual(releases["1.149.0"]["archive_sha256_status"], "verified")
        release_149_native = json.loads(
            (ROOT / releases["1.149.0"]["manifests"]["native_artifacts"]).read_text()
        )
        self.assertFalse(release_149_native["release_ready"])
        evidence = release_149_native["release_gate"]["required_evidence"]
        self.assertEqual(sum(evidence.values()), 1)
        self.assertEqual(len(evidence), 15)


    def test_native_addon_replacements_use_shared_payload_paths(self):
        releases = self.validate_catalog()
        for version, release in releases.items():
            manifest_path = ROOT / release["manifests"]["native_artifacts"]
            policy = json.loads(manifest_path.read_text())
            replacements = [
                item for item in policy["artifacts"]
                if item.get("disposition") == "replace" and item["path"] != "node"
            ]
            self.assertEqual(len(replacements), 7, version)
            for item in replacements:
                self.assertEqual(
                    item["replacement"]["path"],
                    "shared-addons/" + item["path"],
                    f"{version}: {item['path']} must point to the one shared addon build",
                )
            node = next(item for item in policy["artifacts"] if item["path"] == "node")
            self.assertEqual(node["replacement"]["path"], "runtime/bin/node")

    def test_release_commits_and_archive_pins_are_explicit(self):
        releases = self.validate_catalog()
        self.assertEqual(
            releases["1.148.0"]["commit"],
            "661626d0e72f97806550790a98fb87116c9db825",
        )
        self.assertEqual(
            releases["1.149.0"]["commit"],
            "fd90a6deb021003d28f232fd2199a70348aa3d28",
        )
        self.assertEqual(
            releases["1.148.0"]["archive_sha256"],
            "489b4132a10cf3f2e4ecd5570f0a010b7117bcd9281147a368010b6bb0aa19d7",
        )
        self.assertEqual(
            releases["1.149.0"]["archive_sha256"],
            "49d19a5ba3fccfa1803e9da7d7852f7cb8db6c5dd0ca7fbfcd5ac862bd6f8de6",
        )
        self.assertEqual(
            releases["1.149.0"]["source_evidence"],
            "runtime/manifest/releases/1.149.0/upstream-evidence.json",
        )

    def test_node_target_must_match_shared_runtime(self):
        catalog = copy.deepcopy(self.catalog)
        catalog["releases"][1]["node_target"] = "25.0.0"
        with self.assertRaisesRegex(ValueError, "differs from shared runtime"):
            self.validate_catalog(catalog)

    def test_default_release_must_have_complete_manifests(self):
        catalog = copy.deepcopy(self.catalog)
        catalog["default_release"] = "1.149.0"
        catalog["releases"][1]["manifest_status"] = "pending"
        with self.assertRaisesRegex(ValueError, "selected release manifests are not complete"):
            self.validate_catalog(catalog)

    def test_duplicate_release_version_is_rejected(self):
        catalog = copy.deepcopy(self.catalog)
        catalog["releases"].append(copy.deepcopy(catalog["releases"][0]))
        with self.assertRaisesRegex(ValueError, "duplicate release version"):
            self.validate_catalog(catalog)

    def test_duplicate_release_commit_is_rejected(self):
        catalog = copy.deepcopy(self.catalog)
        catalog["releases"][1]["commit"] = catalog["releases"][0]["commit"]
        with self.assertRaisesRegex(ValueError, "duplicate release commit"):
            self.validate_catalog(catalog)

    def test_manifest_paths_must_be_unique_between_releases(self):
        catalog = copy.deepcopy(self.catalog)
        catalog["releases"][1]["manifests"]["patches"] = catalog["releases"][0]["manifests"]["patches"]
        with self.assertRaisesRegex(ValueError, "manifest path is shared"):
            self.validate_catalog(catalog)

    def test_manifest_path_traversal_is_rejected(self):
        catalog = copy.deepcopy(self.catalog)
        catalog["releases"][1]["manifests"]["patches"] = "runtime/manifest/releases/1.149.0/../../patches.json"
        with self.assertRaisesRegex(ValueError, "unsafe relative path"):
            self.validate_catalog(catalog)

    def test_archive_sha256_must_be_a_full_lowercase_digest(self):
        catalog = copy.deepcopy(self.catalog)
        catalog["releases"][1]["archive_sha256"] = "not-a-hash"
        with self.assertRaisesRegex(ValueError, "expected 64 lowercase hexadecimal characters"):
            self.validate_catalog(catalog)

    def test_complete_release_requires_verified_archive_digest(self):
        catalog = copy.deepcopy(self.catalog)
        catalog["releases"][1]["archive_sha256_status"] = "declared_unverified"
        catalog["releases"][1]["manifest_status"] = "complete"
        with self.assertRaisesRegex(ValueError, "complete release requires a verified"):
            self.validate_catalog(catalog)

    def test_catalog_rejects_unknown_manifest_status(self):
        catalog = copy.deepcopy(self.catalog)
        catalog["releases"][1]["manifest_status"] = "mostly-done"
        with self.assertRaisesRegex(ValueError, "manifest_status: expected one of"):
            self.validate_catalog(catalog)

    def test_patch_manifest_is_bound_to_selected_release(self):
        releases = self.validate_catalog()
        validate_manifests.validate_patches(self.patches, releases["1.148.0"])
        with self.assertRaisesRegex(ValueError, "do not match selected server release 1.149.0"):
            validate_manifests.validate_patches(self.patches, releases["1.149.0"])

    def test_extension_exclusion_identity_is_catalog_driven(self):
        releases = self.validate_catalog()
        document = copy.deepcopy(self.exclusions)
        document["upstream"] = {
            "version": releases["1.149.0"]["version"],
            "commit": releases["1.149.0"]["commit"],
        }
        validate_manifests.validate_bionic_extension_exclusions(
            document, releases["1.149.0"]
        )

    def test_native_policy_identity_is_catalog_driven(self):
        releases = self.validate_catalog()
        document = copy.deepcopy(self.policy)
        document["upstream"] = {
            "version": releases["1.149.0"]["version"],
            "commit": releases["1.149.0"]["commit"],
        }
        validate_manifests.validate_native_artifact_policy(
            document, self.addons, releases["1.149.0"]
        )

    def test_complete_manifest_identity_must_match_catalog_release(self):
        releases = self.validate_catalog()
        document = copy.deepcopy(self.exclusions)
        with self.assertRaisesRegex(ValueError, "does not match selected release 1.149.0"):
            validate_manifests.validate_bionic_extension_exclusions(
                document, releases["1.149.0"]
            )

    def test_release_149_archive_digest_matches_collector_evidence(self):
        releases = self.validate_catalog()
        release = releases["1.149.0"]
        evidence = json.loads((ROOT / release["source_evidence"]).read_text())
        archive = evidence["release"]["archive"]
        self.assertEqual(release["archive_sha256_status"], "verified")
        self.assertEqual(archive["status"], "match")
        self.assertEqual(archive["observed_archive_sha256"], release["archive_sha256"])

    def test_release_149_verified_archive_rejects_mismatching_observation(self):
        releases = self.validate_catalog()
        release = releases["1.149.0"]
        manifest_paths = release["manifests"]
        patches = json.loads((ROOT / manifest_paths["patches"]).read_text())
        exclusions = json.loads((ROOT / manifest_paths["extension_exclusions"]).read_text())
        native = json.loads((ROOT / manifest_paths["native_artifacts"]).read_text())
        evidence = json.loads((ROOT / release["source_evidence"]).read_text())
        evidence["release"]["archive"]["observed_archive_sha256"] = "0" * 64
        with self.assertRaisesRegex(ValueError, "verified archive digest lacks matching collector evidence"):
            validate_manifests.validate_release_source_evidence(
                evidence, release, patches, exclusions, native, self.addons
            )

    def test_release_149_manifests_match_actual_upstream_evidence(self):
        releases = self.validate_catalog()
        release = releases["1.149.0"]
        manifest_paths = release["manifests"]
        patches = json.loads((ROOT / manifest_paths["patches"]).read_text())
        exclusions = json.loads((ROOT / manifest_paths["extension_exclusions"]).read_text())
        native = json.loads((ROOT / manifest_paths["native_artifacts"]).read_text())
        evidence = json.loads((ROOT / release["source_evidence"]).read_text())
        validate_manifests.validate_patches(patches, release)
        validate_manifests.validate_bionic_extension_exclusions(exclusions, release)
        validate_manifests.validate_native_artifact_policy(native, self.addons, release)
        validate_manifests.validate_release_source_evidence(
            evidence, release, patches, exclusions, native, self.addons
        )
        self.assertEqual(len(native["artifacts"]), 25)
        self.assertEqual(len(patches["patches"]), 4)
        self.assertEqual(len(patches["blocked_patches"]), 0)
        self.assertEqual(len(patches["superseded_upstream_patches"]), 1)
        adapted = patches["patches"][-1]
        self.assertEqual(adapted["id"], "bionic-disable-copilot-sandbox-certificate-commands")
        self.assertEqual(adapted["base_sha256"], "b08fa2b2f3f53709081a931ec073400512c49bd75b7c40b33456e2c9de688b38")
        self.assertEqual(adapted["result_sha256"], "67022df6d3f242e9994fe8282a31dd29c084e6277a42cfd0e368989e47b9fa31")

    def test_release_149_native_hash_must_match_source_evidence(self):
        releases = self.validate_catalog()
        release = releases["1.149.0"]
        patches = json.loads((ROOT / release["manifests"]["patches"]).read_text())
        exclusions = json.loads((ROOT / release["manifests"]["extension_exclusions"]).read_text())
        native = json.loads((ROOT / release["manifests"]["native_artifacts"]).read_text())
        evidence = json.loads((ROOT / release["source_evidence"]).read_text())
        native["artifacts"][0]["upstream_sha256"] = "0" * 64
        with self.assertRaisesRegex(ValueError, "upstream SHA-256 differs from evidence"):
            validate_manifests.validate_release_source_evidence(
                evidence, release, patches, exclusions, native, self.addons
            )

    def test_superseded_upstream_patch_is_bound_to_release_specific_replacement(self):
        releases = self.validate_catalog()
        release = releases["1.149.0"]
        patches = json.loads((ROOT / release["manifests"]["patches"]).read_text())
        superseded = copy.deepcopy(patches)
        superseded["superseded_upstream_patches"][0]["replacement_patch_id"] = "missing-release-patch"
        with self.assertRaisesRegex(ValueError, "release-specific replacement patch is missing"):
            validate_manifests.validate_patches(superseded, release)

    def test_superseded_patch_record_must_match_source_evidence(self):
        releases = self.validate_catalog()
        release = releases["1.149.0"]
        patches = json.loads((ROOT / release["manifests"]["patches"]).read_text())
        exclusions = json.loads((ROOT / release["manifests"]["extension_exclusions"]).read_text())
        native = json.loads((ROOT / release["manifests"]["native_artifacts"]).read_text())
        evidence = json.loads((ROOT / release["source_evidence"]).read_text())
        patches["superseded_upstream_patches"][0]["observed_occurrences"] = 1
        with self.assertRaisesRegex(ValueError, "superseded source operation must document an occurrence mismatch"):
            validate_manifests.validate_patches(patches, release)
        patches["superseded_upstream_patches"][0]["observed_occurrences"] = 0
        patches["superseded_upstream_patches"][0]["source_descriptor_sha256"] = "0" * 64
        with self.assertRaisesRegex(ValueError, "superseded record differs from upstream observation"):
            validate_manifests.validate_release_source_evidence(
                evidence, release, patches, exclusions, native, self.addons
            )

    def test_blocked_patch_prevents_release_completion(self):
        releases = self.validate_catalog()
        release = copy.deepcopy(releases["1.149.0"])
        release["manifest_status"] = "complete"
        patches = json.loads((ROOT / release["manifests"]["patches"]).read_text())
        patches["blocked_patches"] = [{
            "id": "synthetic-unresolved-patch",
            "target_version": release["version"],
            "target_commit": release["commit"],
            "target_file": "out/server-main.js",
            "base_sha256": "0" * 64,
            "base_provenance": "verified_prior_patch:bionic-disable-agent-host",
            "source_descriptor_path": "dependencies/patches/bionic-disable-copilot-sandbox-certificate-commands.patch.json",
            "source_descriptor_sha256": "3e47f0f7d3d1efcfa8b0445ffc2d9e061f0f7e84171f175b5f8c65d24e2a27a6",
            "expected_occurrences": 1,
            "observed_occurrences": 0,
            "status": "blocked_upstream_match_count_mismatch",
            "reason": "synthetic unresolved patch for release gate test",
        }]
        with self.assertRaisesRegex(ValueError, "blocked patch operations cannot be complete"):
            validate_manifests.validate_patches(patches, release)


if __name__ == "__main__":
    unittest.main()
