#!/usr/bin/env python3
"""Validate repository dependency and runtime manifests without fetching."""

from __future__ import annotations

import base64
import binascii
import hashlib
import json
import re
import sys
from pathlib import Path
from urllib.parse import urlparse

ROOT = Path(__file__).resolve().parents[1]

FILES = (
    "dependencies/upstream.lock.json",
    "runtime/manifest/runtime.json",
    "runtime/manifest/addons.json",
    "runtime/manifest/patches.json",
    "runtime/manifest/bionic-extension-exclusions.json",
    "runtime/manifest/native-artifacts.json",
    "ci/toolchain.lock.json",
)

SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
COMMIT_RE = re.compile(r"^[0-9a-f]{40}$")


def fail(message: str) -> None:
    raise ValueError(message)


def require_string(value: object, label: str) -> str:
    if not isinstance(value, str) or not value:
        fail(f"{label}: expected non-empty string")
    return value


def require_object(value: object, label: str) -> dict:
    if not isinstance(value, dict):
        fail(f"{label}: expected object")
    return value


def require_list(document: dict, key: str, label: str) -> list:
    value = document.get(key)
    if not isinstance(value, list):
        fail(f"{label}.{key}: expected array")
    return value


def validate_sha256(value: object, label: str) -> None:
    if not isinstance(value, str) or not SHA256_RE.fullmatch(value):
        fail(f"{label}: expected 64 lowercase hexadecimal characters")


def validate_relative_path(value: object, label: str) -> None:
    path_text = require_string(value, label)
    path = Path(path_text)

    if path.is_absolute() or ".." in path.parts:
        fail(f"{label}: unsafe relative path")


def validate_addon_source_patch(value: object, label: str) -> None:
    patch = require_object(value, label)

    require_string(patch.get("id"), f"{label}.id")
    operation = require_string(patch.get("operation"), f"{label}.operation")
    if operation != "exact_byte_replacement":
        fail(f"{label}.operation: unsupported operation {operation}")

    validate_relative_path(patch.get("target_file"), f"{label}.target_file")
    validate_sha256(
        patch.get("expected_source_sha256"), f"{label}.expected_source_sha256"
    )
    validate_sha256(
        patch.get("expected_result_sha256"), f"{label}.expected_result_sha256"
    )

    occurrences = patch.get("expected_occurrences")
    if not isinstance(occurrences, int) or isinstance(occurrences, bool) or occurrences < 1:
        fail(f"{label}.expected_occurrences: expected a positive integer")

    find = require_string(patch.get("find"), f"{label}.find")
    replace = require_string(patch.get("replace"), f"{label}.replace")
    if find == replace:
        fail(f"{label}: the replacement does not change the source")
    require_string(patch.get("description"), f"{label}.description")


def validate_integrity(value: object, label: str) -> None:
    integrity = require_string(value, label)

    if not integrity.startswith("sha512-"):
        fail(f"{label}: expected SHA-512 SRI")

    encoded = integrity[len("sha512-"):]

    try:
        decoded = base64.b64decode(encoded, validate=True)
    except (ValueError, binascii.Error):
        fail(f"{label}: invalid Base64")

    if len(decoded) != 64:
        fail(f"{label}: SHA-512 digest must contain 64 bytes")


def load_json(relative: str) -> dict:
    path = ROOT / relative

    with path.open("r", encoding="utf-8") as handle:
        value = json.load(handle)

    document = require_object(value, relative)

    if document.get("schema_version") != 1:
        fail(f"{relative}: unsupported or missing schema_version")

    return document


def validate_lock(document: dict) -> dict:
    entries = {}

    for index, raw in enumerate(
        require_list(document, "dependencies", "upstream.lock.json")
    ):
        label = f"upstream.lock.json dependencies[{index}]"
        dependency = require_object(raw, label)

        name = require_string(dependency.get("name"), f"{label}.name")
        version = require_string(dependency.get("version"), f"{label}.version")
        repository = require_string(
            dependency.get("repository"), f"{label}.repository"
        )
        source_type = require_string(
            dependency.get("source_type"), f"{label}.source_type"
        )

        if name in entries:
            fail(f"{label}: duplicate dependency {name}")

        if not urlparse(repository).scheme:
            fail(f"{label}: repository URL has no scheme")

        patches = dependency.get("patches", [])
        if not isinstance(patches, list) or not all(
            isinstance(item, str) for item in patches
        ):
            fail(f"{label}.patches: expected array of strings")

        if source_type == "git":
            commit = require_string(
                dependency.get("commit"), f"{label}.commit"
            )
            if not COMMIT_RE.fullmatch(commit):
                fail(f"{label}.commit: invalid full Git SHA")

        elif source_type == "npm":
            if dependency.get("commit") is not None:
                fail(f"{label}: npm entry must not claim a Git commit")

            tarball = require_string(
                dependency.get("tarball"), f"{label}.tarball"
            )
            if urlparse(tarball).scheme != "https":
                fail(f"{label}.tarball: HTTPS required")

            validate_integrity(
                dependency.get("integrity"), f"{label}.integrity"
            )

        else:
            fail(f"{label}.source_type: unsupported source type")

        entries[name] = {
            "version": version,
            "source_type": source_type,
        }

    return entries


def validate_local_sha256(relative_path: str, expected: str, label: str) -> None:
    path = ROOT / relative_path
    try:
        resolved = path.resolve(strict=True)
        resolved.relative_to(ROOT.resolve(strict=True))
    except (OSError, ValueError) as error:
        fail(f"{label}: file is missing or escapes the repository root ({error})")
    current = ROOT
    for part in Path(relative_path).parts:
        current = current / part
        if current.is_symlink():
            fail(f"{label}: symlink component is not permitted: {current}")
    if not resolved.is_file():
        fail(f"{label}: expected a regular file at {relative_path}")
    actual = hashlib.sha256(resolved.read_bytes()).hexdigest()
    if actual != expected:
        fail(f"{label}: SHA-256 mismatch for {relative_path}: expected {expected}, got {actual}")


def validate_runtime(document: dict) -> None:
    runtime = require_object(document.get("runtime"), "runtime.json.runtime")

    for field in ("name", "version", "architecture", "platform", "status"):
        require_string(runtime.get(field), f"runtime.json.runtime.{field}")

    validate_sha256(runtime.get("sha256"), "runtime.json.runtime.sha256")

    if runtime.get("artifact") is not None:
        validate_relative_path(
            runtime["artifact"], "runtime.json.runtime.artifact"
        )

    source = require_object(
        runtime.get("source"), "runtime.json.runtime.source"
    )

    for field in (
        "type", "repository", "suite", "package",
        "package_version", "package_architecture",
    ):
        require_string(source.get(field), f"runtime.json.source.{field}")

    validate_relative_path(
        source.get("package_file"), "runtime.json.source.package_file"
    )
    validate_sha256(
        source.get("package_sha256"), "runtime.json.source.package_sha256"
    )

    shim = require_object(document.get("platform_shim"), "runtime.json.platform_shim")
    validate_relative_path(shim.get("artifact"), "runtime.json.platform_shim.artifact")
    validate_sha256(shim.get("sha256"), "runtime.json.platform_shim.sha256")
    validate_local_sha256(shim["artifact"], shim["sha256"], "runtime.json.platform_shim")
    require_string(shim.get("purpose"), "runtime.json.platform_shim.purpose")
    additional_shims = document.get("additional_shims", [])
    if not isinstance(additional_shims, list):
        fail("runtime.json.additional_shims: expected array")
    seen_shims = set()
    for index, raw in enumerate(additional_shims):
        label = f"runtime.json.additional_shims[{index}]"
        shim_item = require_object(raw, label)
        name = require_string(shim_item.get("name"), f"{label}.name")
        if name in seen_shims:
            fail(f"{label}: duplicate shim name {name}")
        seen_shims.add(name)
        validate_relative_path(shim_item.get("artifact"), f"{label}.artifact")
        validate_sha256(shim_item.get("sha256"), f"{label}.sha256")
        validate_local_sha256(shim_item["artifact"], shim_item["sha256"], label)
        require_string(shim_item.get("status"), f"{label}.status")

    for index, raw in enumerate(
        require_list(document, "bundled_libraries", "runtime.json")
    ):
        label = f"runtime.json.bundled_libraries[{index}]"
        library = require_object(raw, label)

        require_string(library.get("name"), f"{label}.name")
        require_string(library.get("status"), f"{label}.status")
        validate_sha256(library.get("sha256"), f"{label}.sha256")

    for index, raw in enumerate(
        require_list(document, "runtime_package_inputs", "runtime.json")
    ):
        label = f"runtime.json.runtime_package_inputs[{index}]"
        dependency = require_object(raw, label)

        for field in (
            "package", "version", "architecture",
            "repository", "suite", "status",
        ):
            require_string(dependency.get(field), f"{label}.{field}")

        validate_relative_path(
            dependency.get("package_file"), f"{label}.package_file"
        )
        validate_sha256(
            dependency.get("package_sha256"), f"{label}.package_sha256"
        )

    for index, raw in enumerate(
        require_list(document, "external_termux_dependencies", "runtime.json")
    ):
        require_string(raw, f"runtime.json.external_termux_dependencies[{index}]")


def validate_addons(document: dict, lock: dict) -> None:
    seen = set()

    for index, raw in enumerate(
        require_list(document, "addons", "addons.json")
    ):
        label = f"addons.json.addons[{index}]"
        addon = require_object(raw, label)

        name = require_string(addon.get("name"), f"{label}.name")
        version = require_string(addon.get("version"), f"{label}.version")

        if name in seen:
            fail(f"{label}: duplicate addon {name}")
        seen.add(name)

        validate_relative_path(
            addon.get("artifact"), f"{label}.artifact"
        )

        require_string(addon.get("artifact_kind"), f"{label}.artifact_kind")
        status = require_string(addon.get("status"), f"{label}.status")

        source_type = require_string(
            addon.get("source_type"), f"{label}.source_type"
        )
        if addon.get("sha256") is None:
            if status != "output-hash-pending-first-CI-build":
                fail(f"{label}.sha256: missing output hash is not explicitly pending")
        else:
            validate_sha256(addon.get("sha256"), f"{label}.sha256")

        device_probe_hash = addon.get("device_probe_sha256")
        if device_probe_hash is not None:
            validate_sha256(device_probe_hash, f"{label}.device_probe_sha256")

        if source_type in ("git", "npm"):
            source_ref = require_string(
                addon.get("source_ref"), f"{label}.source_ref"
            )

            locked = lock.get(source_ref)
            if locked is None:
                fail(f"{label}: {source_ref} missing from upstream lock")

            if locked["source_type"] != source_type:
                fail(f"{label}: source type differs from upstream lock")

            if locked["version"] != version:
                fail(f"{label}: version differs from upstream lock")

        elif source_type == "project":
            if addon.get("source_ref") is not None:
                fail(f"{label}: project addon must not claim upstream source")

            revision = addon.get("source_revision")
            if revision is not None and not COMMIT_RE.fullmatch(revision):
                fail(f"{label}: invalid project source revision")

            require_string(
                addon.get("source_revision_status"),
                f"{label}.source_revision_status",
            )

        else:
            fail(f"{label}: unsupported source type {source_type}")

        source_patch = addon.get("source_patch")
        if source_patch is not None:
            validate_addon_source_patch(source_patch, f"{label}.source_patch")


def validate_patches(document: dict) -> None:
    target_commits = set()
    target_versions = set()
    chains: dict[str, list[dict]] = {}
    patch_dir = (ROOT / "dependencies/patches").resolve(strict=True)

    for index, raw in enumerate(require_list(document, "patches", "patches.json")):
        label = f"patches.json.patches[{index}]"
        patch = require_object(raw, label)

        patch_id = require_string(patch.get("id"), f"{label}.id")
        file_rel = require_string(patch.get("file"), f"{label}.file")
        validate_relative_path(file_rel, f"{label}.file")
        validate_sha256(patch.get("sha256"), f"{label}.sha256")
        commit = require_string(patch.get("target_commit"), f"{label}.target_commit")
        if not COMMIT_RE.fullmatch(commit):
            fail(f"{label}.target_commit: invalid full Git SHA")
        version = require_string(patch.get("target_version"), f"{label}.target_version")
        target_file = require_string(patch.get("target_file"), f"{label}.target_file")
        validate_relative_path(target_file, f"{label}.target_file")
        base_hash = patch.get("base_sha256")
        result_hash = patch.get("result_sha256")
        validate_sha256(base_hash, f"{label}.base_sha256")
        validate_sha256(result_hash, f"{label}.result_sha256")
        provenance = require_string(patch.get("base_provenance"), f"{label}.base_provenance")

        descriptor_path = ROOT / file_rel
        try:
            descriptor_real = descriptor_path.resolve(strict=True)
            descriptor_real.relative_to(patch_dir)
        except (OSError, ValueError) as error:
            fail(f"{label}.file: descriptor is missing or escapes dependencies/patches ({error})")
        if descriptor_path.is_symlink() or not descriptor_real.is_file():
            fail(f"{label}.file: descriptor must be a regular non-symlink file")
        descriptor_bytes = descriptor_real.read_bytes()
        if hashlib.sha256(descriptor_bytes).hexdigest() != patch["sha256"]:
            fail(f"{label}.sha256: descriptor hash mismatch")
        try:
            descriptor = require_object(json.loads(descriptor_bytes.decode("utf-8")), f"{label}.descriptor")
        except (UnicodeDecodeError, json.JSONDecodeError) as error:
            fail(f"{label}.file: invalid UTF-8 JSON descriptor ({error})")
        if descriptor.get("schema_version") != 1 or descriptor.get("id") != patch_id:
            fail(f"{label}: descriptor schema or id mismatch")
        target = require_object(descriptor.get("target"), f"{label}.descriptor.target")
        if target.get("product") != "VS Code Server" or target.get("version") != version or target.get("commit") != commit:
            fail(f"{label}: descriptor target identity differs from manifest")
        if descriptor.get("target_file") != target_file:
            fail(f"{label}: descriptor target_file differs from manifest")
        if descriptor.get("expected_source_sha256") != base_hash:
            fail(f"{label}: descriptor source hash differs from manifest")
        if descriptor.get("expected_result_sha256") != result_hash:
            fail(f"{label}: descriptor result hash differs from manifest")
        if descriptor.get("base_provenance") != provenance:
            fail(f"{label}: descriptor base provenance differs from manifest")
        if descriptor.get("operation") != "exact_byte_replacement":
            fail(f"{label}: unsupported patch operation")

        target_commits.add(commit)
        target_versions.add(version)
        chains.setdefault(target_file, []).append({
            "id": patch_id,
            "base_sha256": base_hash,
            "result_sha256": result_hash,
            "base_provenance": provenance,
        })

    for target_file, chain in chains.items():
        first = chain[0]
        if first["base_provenance"] != "verified_upstream" and not first["base_provenance"].startswith("probe_backup_unverified"):
            fail(f"patch chain {target_file}: first patch must identify upstream or explicitly unverified probe provenance")
        for previous, current in zip(chain, chain[1:]):
            expected_provenance = f"verified_prior_patch:{previous['id']}"
            if current["base_sha256"] != previous["result_sha256"]:
                fail(f"patch chain {target_file}: {current['id']} base hash does not equal {previous['id']} result hash")
            if current["base_provenance"] != expected_provenance:
                fail(f"patch chain {target_file}: {current['id']} provenance must be {expected_provenance}")

    if len(target_commits) != 1 or len(target_versions) != 1:
        fail("patches.json: all patches must target exactly one server commit and version")


def validate_bionic_extension_exclusions(document: dict) -> None:
    if document.get("profile") != "termux-bionic-aarch64":
        fail("bionic-extension-exclusions.json.profile: unexpected target profile")
    upstream = require_object(document.get("upstream"), "bionic-extension-exclusions.json.upstream")
    if upstream != {"version": "1.148.0", "commit": "661626d0e72f97806550790a98fb87116c9db825"}:
        fail("bionic-extension-exclusions.json.upstream: unexpected version or commit")
    exclusions = require_list(document, "exclusions", "bionic-extension-exclusions.json")
    if len(exclusions) != 1:
        fail("bionic-extension-exclusions.json: exactly one reviewed exclusion is required")
    item = require_object(exclusions[0], "bionic-extension-exclusions.json.exclusions[0]")
    expected = {
        "extension_id": "GitHub.copilot-chat",
        "publisher": "GitHub",
        "name": "copilot-chat",
        "path": "extensions/copilot",
        "action": "remove",
    }
    for key, value in expected.items():
        if item.get(key) != value:
            fail(f"bionic-extension-exclusions.json: unexpected {key}")
    validate_relative_path(item.get("path"), "bionic-extension-exclusions.json.exclusions[0].path")
    reason = require_string(item.get("reason"), "bionic-extension-exclusions.json.exclusions[0].reason")
    if len(reason.strip()) < 20:
        fail("bionic-extension-exclusions.json: exclusion reason is too short")
    if set(item) != set(expected) | {"reason"}:
        fail("bionic-extension-exclusions.json: unexpected exclusion fields")


NATIVE_ARTIFACT_ABIS = {"static-musl", "bionic", "glibc", "linux", "upstream-glibc", "upstream-native"}


def validate_native_artifact_policy(document: dict, addons_document: dict) -> None:
    upstream = require_object(document.get("upstream"), "native-artifacts.json.upstream")
    if upstream.get("version") != "1.148.0":
        fail("native-artifacts.json.upstream.version: unexpected version")
    if upstream.get("commit") != "661626d0e72f97806550790a98fb87116c9db825":
        fail("native-artifacts.json.upstream.commit: unexpected commit")

    release_ready = document.get("release_ready")
    if not isinstance(release_ready, bool):
        fail("native-artifacts.json.release_ready: expected boolean")
    gate = require_object(document.get("release_gate"), "native-artifacts.json.release_gate")
    blocking = gate.get("blocking_dispositions")
    if not isinstance(blocking, list) or not {"conditional", "unresolved"}.issubset(set(blocking)):
        fail("native-artifacts.json.release_gate.blocking_dispositions: conditional and unresolved are required")
    if gate.get("unknown_artifacts_block") is not True:
        fail("native-artifacts.json.release_gate.unknown_artifacts_block: must be true")
    evidence = require_object(gate.get("required_evidence"), "native-artifacts.json.release_gate.required_evidence")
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
    if set(evidence) != required_evidence:
        fail("native-artifacts.json.release_gate.required_evidence: gate names differ from the required release contract")
    if any(not isinstance(value, bool) for value in evidence.values()):
        fail("native-artifacts.json.release_gate.required_evidence: every gate must be boolean")

    addons = require_list(addons_document, "addons", "addons.json")
    pending = []
    for index, raw in enumerate(addons):
        addon = require_object(raw, f"addons.json.addons[{index}]")
        if addon.get("sha256") is None:
            pending.append(require_string(addon.get("name"), f"addons.json.addons[{index}].name"))
    if release_ready and (pending or not all(evidence.values())):
        fail("native-artifacts.json.release_ready cannot be true while addon hashes or required device/build evidence are pending")
    # The gate and the manifest pins must describe the same state. A gate that
    # claims pinned hashes while the manifest still carries pending ones, or a
    # manifest whose hashes are all pinned while the gate still denies it, both
    # hide the real release state from the build.
    hashes_pinned_gate = evidence.get("native_addon_output_hashes_pinned")
    if hashes_pinned_gate and pending:
        fail(
            "native-artifacts.json.release_gate.required_evidence.native_addon_output_hashes_pinned"
            " cannot be true while addon output hashes are pending: " + ", ".join(pending)
        )
    if not hashes_pinned_gate and not pending and addons:
        fail(
            "native-artifacts.json.release_gate.required_evidence.native_addon_output_hashes_pinned"
            " must be true once every addon output hash is pinned"
        )
    artifacts = require_list(document, "artifacts", "native-artifacts.json")
    for index, raw in enumerate(artifacts):
        artifact = require_object(raw, f"native-artifacts.json.artifacts[{index}]")
        if release_ready and artifact.get("disposition") in {"conditional", "unresolved"}:
            fail("native-artifacts.json.release_ready cannot be true with blocking ELF dispositions")
        if release_ready and artifact.get("disposition") == "keep" and artifact.get("abi") == "unknown":
            fail("native-artifacts.json.release_ready cannot be true while a kept ELF ABI is unknown")
        abi = artifact.get("abi")
        if not isinstance(abi, str) or abi not in NATIVE_ARTIFACT_ABIS:
            fail(f"native-artifacts.json.artifacts[{index}].abi: unknown ABI classification {abi!r}")
        if abi == "static-musl":
            digest = artifact.get("upstream_sha256")
            if not isinstance(digest, str) or len(digest) != 64 or any(c not in "0123456789abcdef" for c in digest):
                fail(f"native-artifacts.json.artifacts[{index}].upstream_sha256: a static artifact requires a pinned lowercase SHA-256")
    require_string(gate.get("release_ready_reason"), "native-artifacts.json.release_gate.release_ready_reason")


def validate_toolchain(document: dict) -> None:
    container = require_object(document.get("termux_container"), "toolchain.lock.json.termux_container")
    require_string(container.get("image"), "toolchain.lock.json.termux_container.image")
    digest = require_string(container.get("digest"), "toolchain.lock.json.termux_container.digest")
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
        fail("toolchain.lock.json.termux_container.digest: invalid pinned image digest")
    workflow = ROOT / ".github/workflows/ci.yml"
    if not workflow.is_file() or f"{container['image']}@{digest}" not in workflow.read_text():
        fail("ci.yml Termux container reference differs from toolchain.lock.json")

    for section in ("termux_packages", "build_tools"):
        values = require_object(document.get(section), f"toolchain.lock.json.{section}")
        if not values:
            fail(f"toolchain.lock.json.{section}: must not be empty")
        for name, version in values.items():
            require_string(name, f"toolchain.lock.json.{section} key")
            require_string(version, f"toolchain.lock.json.{section}.{name}")

    npm = require_object(document.get("npm_cli"), "toolchain.lock.json.npm_cli")
    repository = require_string(npm.get("repository"), "toolchain.lock.json.npm_cli.repository")
    if urlparse(repository).scheme != "https":
        fail("toolchain.lock.json.npm_cli.repository: HTTPS required")
    commit = require_string(npm.get("commit"), "toolchain.lock.json.npm_cli.commit")
    if not COMMIT_RE.fullmatch(commit):
        fail("toolchain.lock.json.npm_cli.commit: invalid full Git SHA")
    for field in ("version", "node_gyp_version"):
        require_string(npm.get(field), f"toolchain.lock.json.npm_cli.{field}")

    server_archive = require_object(document.get("server_archive"), "toolchain.lock.json.server_archive")
    archive_status = require_string(server_archive.get("sha256_status"), "toolchain.lock.json.server_archive.sha256_status")
    if server_archive.get("sha256") is None:
        if archive_status != "pending-first-CI-download":
            fail("toolchain.lock.json.server_archive.sha256: missing digest must be explicitly pending")
    else:
        validate_sha256(server_archive.get("sha256"), "toolchain.lock.json.server_archive.sha256")
        if archive_status != "pinned":
            fail("toolchain.lock.json.server_archive.sha256_status: digest must be marked pinned")

    addon_api = require_object(document.get("node_addon_api"), "toolchain.lock.json.node_addon_api")
    for addon_name, raw in addon_api.items():
        entry = require_object(raw, f"toolchain.lock.json.node_addon_api.{addon_name}")
        for field in ("version", "tarball", "package_spec"):
            require_string(entry.get(field), f"toolchain.lock.json.node_addon_api.{addon_name}.{field}")
        if urlparse(entry["tarball"]).scheme != "https":
            fail(f"toolchain.lock.json.node_addon_api.{addon_name}.tarball: HTTPS required")
        validate_integrity(entry.get("integrity"), f"toolchain.lock.json.node_addon_api.{addon_name}.integrity")

def validate() -> None:
    documents = {
        name: load_json(name)
        for name in FILES
    }

    lock = validate_lock(documents["dependencies/upstream.lock.json"])

    validate_runtime(documents["runtime/manifest/runtime.json"])
    validate_addons(documents["runtime/manifest/addons.json"], lock)
    validate_patches(documents["runtime/manifest/patches.json"])
    validate_bionic_extension_exclusions(documents["runtime/manifest/bionic-extension-exclusions.json"])
    validate_native_artifact_policy(
        documents["runtime/manifest/native-artifacts.json"],
        documents["runtime/manifest/addons.json"],
    )
    validate_toolchain(documents["ci/toolchain.lock.json"])

    runtime_doc = documents["runtime/manifest/runtime.json"]
    toolchain = documents["ci/toolchain.lock.json"]
    if runtime_doc["runtime"]["version"] != toolchain["termux_packages"]["nodejs-lts"]:
        fail("runtime Node version differs from the pinned Termux nodejs-lts package")
    for item in runtime_doc["runtime_package_inputs"]:
        if item["package"] in toolchain["termux_packages"] and item["version"] != toolchain["termux_packages"][item["package"]]:
            fail(f"runtime package input version differs from toolchain lock: {item['package']}")
    if "getconf" not in runtime_doc["external_termux_dependencies"]:
        fail("runtime.json: getconf is required by the Remote-SSH bootstrap and must be a package dependency")
    if toolchain["termux_packages"].get("getconf") != "0.6-1":
        fail("toolchain.lock.json: getconf must be pinned to the reviewed Termux package version 0.6-1")

    print(f"Validated {len(FILES)} JSON manifests.")
    print("Git commits and npm SHA-512 integrity metadata: valid.")
    print("Runtime, addon, patch, extension exclusion and native release-gate structures: valid.")
    print("No downloads, builds or device tests performed.")


if __name__ == "__main__":
    try:
        validate()
    except (OSError, json.JSONDecodeError, ValueError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        raise SystemExit(1)
