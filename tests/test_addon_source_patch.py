"""Regression test for the manifest-pinned native addon source patch.

The pinned Termux node headers ship `config.gypi` with the gyp variable
`OS: "android"`, and node-gyp copies those variables into the generated build
configuration. The upstream kerberos `binding.gyp` only selects its Unix/GSS
sources and its MIT krb5 link settings for `OS=="mac" or OS=="linux"`, so on
Android the addon compiled without `src/unix/kerberos_unix.cc`. The
`KerberosClient::Step` and `KerberosServer::Step` methods then stayed
undefined and the addon failed to load:

    Error: dlopen failed: cannot locate symbol
    "_ZN13node_kerberos14KerberosClient4StepERKN4Napi12CallbackInfoE"

The fixture in `tests/fixtures` is the unmodified `binding.gyp` of the pinned
`kerberos` 2.1.1 npm tarball. Its SHA-256 matches the integrity value of that
tarball in `dependencies/upstream.lock.json`, so the pinned source hash in
`runtime/manifest/addons.json` refers to the real upstream bytes.
"""

from __future__ import annotations

import copy
import hashlib
import json
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TOOL = ROOT / "ci" / "apply-addon-source-patch.py"
MANIFEST = ROOT / "runtime" / "manifest" / "addons.json"
FIXTURE = ROOT / "tests" / "fixtures" / "kerberos-2.1.1-binding.gyp"
ADDON = "kerberos"


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def load_manifest() -> dict:
    return json.loads(MANIFEST.read_text(encoding="utf-8"))


def addon_record(document: dict) -> dict:
    for entry in document["addons"]:
        if entry["name"] == ADDON:
            return entry
    raise AssertionError(f"the manifest does not declare the addon {ADDON}")


class AddonSourcePatchTest(unittest.TestCase):
    def setUp(self) -> None:
        self.workspace = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.workspace, True)
        self.source = self.workspace / "source"
        self.source.mkdir()
        shutil.copyfile(FIXTURE, self.source / "binding.gyp")
        self.patch = addon_record(load_manifest())["source_patch"]

    def run_tool(self, manifest: Path, addon: str = ADDON) -> subprocess.CompletedProcess:
        return subprocess.run(
            [
                sys.executable,
                str(TOOL),
                "--manifest",
                str(manifest),
                "--addon",
                addon,
                "--source-dir",
                str(self.source),
            ],
            capture_output=True,
            text=True,
            check=False,
        )

    def write_manifest(self, patch: dict) -> Path:
        document = load_manifest()
        for entry in document["addons"]:
            if entry["name"] == ADDON:
                entry["source_patch"] = patch
        path = self.workspace / "addons.json"
        path.write_text(json.dumps(document), encoding="utf-8")
        return path

    def test_fixture_is_the_pinned_upstream_source(self) -> None:
        self.assertEqual(
            sha256(FIXTURE.read_bytes()),
            self.patch["expected_source_sha256"],
            "the fixture is not the pinned upstream binding.gyp",
        )

    def test_patch_produces_the_pinned_result(self) -> None:
        result = self.run_tool(MANIFEST)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("ADDON_SOURCE_PATCH kerberos kerberos-android-unix-sources", result.stdout)
        patched = (self.source / "binding.gyp").read_bytes()
        self.assertEqual(sha256(patched), self.patch["expected_result_sha256"])
        self.assertEqual(
            patched.count(b'OS=="mac" or OS=="linux" or OS=="android"'),
            self.patch["expected_occurrences"],
        )
        self.assertEqual(
            re.findall(rb'OS=="mac" or OS=="linux"(?! or OS=="android")', patched),
            [],
            "an upstream condition still selects the Unix sources for OS=linux only",
        )

    def test_patch_is_not_applied_twice(self) -> None:
        self.assertEqual(self.run_tool(MANIFEST).returncode, 0)
        second = self.run_tool(MANIFEST)
        self.assertNotEqual(second.returncode, 0)
        self.assertIn("pinned upstream source hash", second.stderr)

    def test_tampered_source_is_rejected(self) -> None:
        target = self.source / "binding.gyp"
        target.write_bytes(target.read_bytes() + b"\n")
        result = self.run_tool(MANIFEST)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("pinned upstream source hash", result.stderr)

    def test_unknown_addon_is_rejected(self) -> None:
        result = self.run_tool(MANIFEST, addon="does-not-exist")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("does not declare the addon", result.stderr)

    def test_wrong_occurrence_count_is_rejected(self) -> None:
        patch = copy.deepcopy(self.patch)
        patch["expected_occurrences"] = 2
        result = self.run_tool(self.write_manifest(patch))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("occurrences of the patched expression", result.stderr)

    def test_replacement_without_the_android_branch_is_rejected(self) -> None:
        patch = copy.deepcopy(self.patch)
        patch["replace"] = 'OS=="mac" or OS=="linux" or OS=="openharmony"'
        result = self.run_tool(self.write_manifest(patch))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("pinned result hash", result.stderr)

    def test_addon_without_declared_patch_is_a_no_op(self) -> None:
        document = load_manifest()
        for entry in document["addons"]:
            if entry["name"] == ADDON:
                del entry["source_patch"]
        path = self.workspace / "addons.json"
        path.write_text(json.dumps(document), encoding="utf-8")
        result = self.run_tool(path)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("ADDON_SOURCE_PATCH_NONE kerberos", result.stdout)


if __name__ == "__main__":
    unittest.main()
