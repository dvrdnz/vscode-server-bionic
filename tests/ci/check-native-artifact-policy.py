#!/usr/bin/env python3
"""Structural and fail-closed checks for the native artifact policy."""

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
POLICY = ROOT / "runtime/manifest/native-artifacts.json"

ALLOWED_DISPOSITIONS = {"keep", "replace", "remove", "conditional", "unresolved"}
ALLOWED_ABIS = {"static-musl", "bionic", "glibc", "linux", "upstream-glibc", "upstream-native"}
REQUIRED_FIELDS = {"path", "format", "arch", "abi", "disposition", "consumer", "evidence"}
BLOCKING_DISPOSITIONS = {"conditional", "unresolved"}


def fail(message: str) -> None:
    print(f"FAIL: {message}", file=sys.stderr)
    raise SystemExit(1)


def main() -> None:
    try:
        data = json.loads(POLICY.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        fail(f"cannot read policy: {exc}")

    if data.get("schema_version") != 1:
        fail("unsupported or missing schema_version")
    upstream = data.get("upstream")
    if not isinstance(upstream, dict):
        fail("upstream must be an object")
    if upstream.get("version") != "1.148.0":
        fail("unexpected upstream version")
    if upstream.get("commit") != "661626d0e72f97806550790a98fb87116c9db825":
        fail("unexpected upstream commit")

    gate = data.get("release_gate")
    if not isinstance(gate, dict):
        fail("release_gate must be an object")
    if gate.get("unknown_artifacts_block") is not True:
        fail("unknown_artifacts_block must be true")
    evidence = gate.get("required_evidence")
    required_evidence = {
        "termux_aarch64_assembly_completed",
        "native_addon_output_hashes_pinned",
        "two_clean_builds_byte_identical",
        "termux_device_package_install_remove",
        "runtime_smoke_device_validation",
        "remote_ssh_device_validation",
        "kerberos_negotiate_challenge",
        "signature_policy_verified_against_upstream_bundle",
        "remote_bootstrap_getconf_verified",
        "large_workspace_watcher_verified",
        "icu_compatibility_warning_resolved",
        "kept_native_abi_verified",
        "pty_lifecycle_device_verified",
        "extension_installation_device_verified",
        "package_upgrade_rollback_device_verified",
    }
    if not isinstance(evidence, dict) or set(evidence) != required_evidence:
        fail("required_evidence must contain the complete release gate set")
    if any(not isinstance(value, bool) for value in evidence.values()):
        fail("every required_evidence gate must be boolean")
    if data.get("release_ready") is True and not all(evidence.values()):
        fail("release_ready cannot be true while any required evidence gate is false")
    unknown_kept = [item.get("path") for item in data.get("artifacts", [])
                    if item.get("disposition") == "keep" and item.get("abi") == "unknown"]
    if unknown_kept:
        fail("kept ELF ABI is unknown: " + ", ".join(unknown_kept))
    blocking = gate.get("blocking_dispositions")
    if not isinstance(blocking, list) or not BLOCKING_DISPOSITIONS.issubset(set(blocking)):
        fail("release gate must block both conditional and unresolved artifacts")

    artifacts = data.get("artifacts")
    if not isinstance(artifacts, list) or not artifacts:
        fail("artifacts must be a non-empty list")
    seen = set()
    blockers = []
    errors = []
    for index, artifact in enumerate(artifacts):
        if not isinstance(artifact, dict):
            errors.append(f"artifact[{index}] must be an object")
            continue
        missing = REQUIRED_FIELDS - artifact.keys()
        if missing:
            errors.append(f"artifact[{index}] missing fields: {', '.join(sorted(missing))}")
            continue
        path = artifact["path"]
        if not isinstance(path, str) or not path:
            errors.append(f"artifact[{index}] has invalid path")
            continue
        candidate = Path(path)
        if candidate.is_absolute() or ".." in candidate.parts:
            errors.append(f"unsafe artifact path: {path}")
        if path in seen:
            errors.append(f"duplicate artifact path: {path}")
        seen.add(path)
        disposition = artifact["disposition"]
        if disposition not in ALLOWED_DISPOSITIONS:
            errors.append(f"{path}: invalid disposition {disposition!r}")
        for field in ("format", "arch", "abi", "consumer", "evidence"):
            if not isinstance(artifact[field], str) or not artifact[field].strip():
                errors.append(f"{path}: {field} must be a non-empty string")
        if isinstance(artifact.get("abi"), str) and artifact["abi"] not in ALLOWED_ABIS:
            errors.append(f"{path}: unknown abi classification {artifact['abi']!r}")
        if artifact.get("abi") == "static-musl":
            digest = artifact.get("upstream_sha256")
            if not isinstance(digest, str) or len(digest) != 64 or any(c not in "0123456789abcdef" for c in digest):
                errors.append(f"{path}: static artifact requires a lowercase SHA-256 upstream_sha256")
        if disposition == "replace":
            replacement = artifact.get("replacement")
            if not isinstance(replacement, dict):
                errors.append(f"{path}: replace requires a structured replacement object")
            else:
                replacement_path = replacement.get("path")
                upstream_sha256 = replacement.get("upstream_sha256")
                if not isinstance(replacement_path, str) or not replacement_path.strip():
                    errors.append(f"{path}: replacement.path is required")
                elif Path(replacement_path).is_absolute() or ".." in Path(replacement_path).parts:
                    errors.append(f"{path}: unsafe replacement.path")
                else:
                    expected_replacement_path = "runtime/bin/node" if path == "node" else "shared-addons/" + path
                    if replacement_path != expected_replacement_path:
                        errors.append(f"{path}: replacement.path must be relative to the shared PAYLOAD as {expected_replacement_path!r}")
                if not isinstance(upstream_sha256, str) or len(upstream_sha256) != 64 or any(c not in "0123456789abcdef" for c in upstream_sha256):
                    errors.append(f"{path}: replacement.upstream_sha256 must be lowercase SHA-256")
        if disposition in BLOCKING_DISPOSITIONS:
            blockers.append(path)

    if errors:
        for error in errors:
            print(f"ERROR: {error}", file=sys.stderr)
        raise SystemExit(1)
    release_ready = data.get("release_ready")
    if not isinstance(release_ready, bool):
        fail("release_ready must be a boolean")
    if blockers and release_ready:
        fail("release_ready cannot be true while conditional/unresolved artifacts exist")

    addons_path = ROOT / "runtime/manifest/addons.json"
    try:
        addon_data = json.loads(addons_path.read_text(encoding="utf-8"))
        addons = addon_data["addons"]
    except (OSError, json.JSONDecodeError, KeyError, TypeError) as exc:
        fail(f"cannot read addon output-hash state: {exc}")
    if not isinstance(addons, list) or not addons:
        fail("addons manifest must contain a non-empty addons list")
    pending_hashes = []
    for i, item in enumerate(addons):
        if not isinstance(item, dict):
            fail(f"addon entry {i} must be an object")
        if item.get("sha256") is None:
            pending_hashes.append(item.get("name", f"addon[{i}]"))
    if release_ready and pending_hashes:
        fail("release_ready cannot be true while addon output hashes are pending: " + ", ".join(pending_hashes))

    release_149 = ROOT / "runtime/manifest/releases/1.149.0/native-artifacts.json"
    try:
        release_149_data = json.loads(release_149.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        fail(f"cannot read 1.149.0 policy: {exc}")
    if release_149_data.get("upstream") != {
        "version": "1.149.0",
        "commit": "fd90a6deb021003d28f232fd2199a70348aa3d28",
    }:
        fail("unexpected 1.149.0 upstream identity")
    release_149_replacements = [
        item for item in release_149_data.get("artifacts", [])
        if item.get("disposition") == "replace"
    ]
    for item in release_149_replacements:
        path = item["path"]
        expected = "runtime/bin/node" if path == "node" else "shared-addons/" + path
        if item.get("replacement", {}).get("path") != expected:
            fail(f"1.149.0 {path}: replacement.path must be {expected!r}")

    print(f"PASS: {len(artifacts)} artifact entries validated")
    print(f"PASS: {len(seen)} unique paths")
    if blockers:
        print(f"PASS: {len(blockers)} blocking ELF dispositions keep release blocked")
    else:
        print("PASS: no conditional or unresolved ELF dispositions")
    if pending_hashes:
        print(f"PASS: {len(pending_hashes)} pending addon hashes independently keep release_ready false")
    pending_evidence = [name for name, value in evidence.items() if not value]
    if pending_evidence:
        print(f"PASS: {len(pending_evidence)} required build/device evidence gates keep release_ready false")
    print("PASS: unknown artifacts are configured to block release")


if __name__ == "__main__":
    main()
