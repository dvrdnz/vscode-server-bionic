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
    "runtime/manifest/server-releases.json",
    "ci/toolchain.lock.json",
)

SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
COMMIT_RE = re.compile(r"^[0-9a-f]{40}$")
VERSION_RE = re.compile(r"^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$")
RELEASE_MANIFEST_KEYS = {
    "patches",
    "native_artifacts",
    "extension_exclusions",
}
RELEASE_MANIFEST_STATES = {"complete", "pending"}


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


def validate_server_releases(document: dict, runtime_version: str) -> dict[str, dict]:
    """Validate the release catalog and return its entries keyed by version.

    A release with complete manifests is fully validated by ``validate()``.
    Pending releases reserve independent manifest paths without pretending
    that their version-specific patch, ELF, or extension policy is complete.
    """
    profile = require_string(document.get("profile"), "server-releases.json.profile")
    if profile != "termux-bionic-aarch64":
        fail("server-releases.json.profile: unexpected target profile")

    if set(document) != {"schema_version", "profile", "default_release", "releases"}:
        fail("server-releases.json: unexpected or missing top-level fields")

    default_version = require_string(
        document.get("default_release"), "server-releases.json.default_release"
    )
    releases = require_list(document, "releases", "server-releases.json")
    if not releases:
        fail("server-releases.json.releases: at least one release is required")

    by_version: dict[str, dict] = {}
    seen_commits: set[str] = set()
    seen_manifest_paths: set[str] = set()

    for index, raw in enumerate(releases):
        label = f"server-releases.json.releases[{index}]"
        release = require_object(raw, label)
        expected_fields = {
            "version", "commit", "archive_sha256", "archive_sha256_status",
            "node_target", "manifest_status", "manifests",
        }
        allowed_fields = expected_fields | {"source_evidence"}
        if not expected_fields.issubset(release) or set(release) - allowed_fields:
            fail(f"{label}: unexpected or missing fields")

        version = require_string(release.get("version"), f"{label}.version")
        if not VERSION_RE.fullmatch(version):
            fail(f"{label}.version: invalid semantic version")
        if version in by_version:
            fail(f"{label}.version: duplicate release version {version}")

        commit = require_string(release.get("commit"), f"{label}.commit")
        if not COMMIT_RE.fullmatch(commit):
            fail(f"{label}.commit: invalid full Git SHA")
        if commit in seen_commits:
            fail(f"{label}.commit: duplicate release commit {commit}")
        seen_commits.add(commit)

        validate_sha256(release.get("archive_sha256"), f"{label}.archive_sha256")
        archive_status = require_string(
            release.get("archive_sha256_status"), f"{label}.archive_sha256_status"
        )
        if archive_status not in {"verified", "declared_unverified"}:
            fail(f"{label}.archive_sha256_status: expected verified or declared_unverified")
        if release.get("manifest_status") == "complete" and archive_status != "verified":
            fail(f"{label}: a complete release requires a verified upstream archive digest")
        source_evidence = release.get("source_evidence")
        if source_evidence is not None:
            validate_relative_path(source_evidence, f"{label}.source_evidence")
        node_target = require_string(release.get("node_target"), f"{label}.node_target")
        if node_target != runtime_version:
            fail(
                f"{label}.node_target: {node_target} differs from shared runtime "
                f"version {runtime_version}"
            )

        manifest_status = require_string(
            release.get("manifest_status"), f"{label}.manifest_status"
        )
        if manifest_status not in RELEASE_MANIFEST_STATES:
            fail(
                f"{label}.manifest_status: expected one of "
                f"{', '.join(sorted(RELEASE_MANIFEST_STATES))}"
            )

        manifests = require_object(release.get("manifests"), f"{label}.manifests")
        if set(manifests) != RELEASE_MANIFEST_KEYS:
            fail(f"{label}.manifests: expected exactly {', '.join(sorted(RELEASE_MANIFEST_KEYS))}")
        for manifest_key, relative_path in manifests.items():
            manifest_label = f"{label}.manifests.{manifest_key}"
            validate_relative_path(relative_path, manifest_label)
            if relative_path in seen_manifest_paths:
                fail(f"{manifest_label}: manifest path is shared by multiple releases")
            seen_manifest_paths.add(relative_path)

        by_version[version] = release

    if default_version not in by_version:
        fail(f"server-releases.json.default_release: unknown release {default_version}")
    if by_version[default_version]["manifest_status"] != "complete":
        fail("server-releases.json.default_release: selected release manifests are not complete")

    return by_version


def validate_upstream_identity(document: dict, expected_release: dict, label: str) -> None:
    """Bind a version-specific manifest to the selected catalog release."""
    upstream = require_object(document.get("upstream"), f"{label}.upstream")
    expected_version = require_string(expected_release.get("version"), "selected release.version")
    expected_commit = require_string(expected_release.get("commit"), "selected release.commit")
    if upstream.get("version") != expected_version:
        fail(f"{label}.upstream.version: does not match selected release {expected_version}")
    if upstream.get("commit") != expected_commit:
        fail(f"{label}.upstream.commit: does not match selected release {expected_commit}")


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
        "type", "repository", "download_mirror", "suite", "package",
        "package_version", "package_architecture",
    ):
        require_string(source.get(field), f"runtime.json.source.{field}")
    repository_url = urlparse(source["repository"])
    mirror_url = urlparse(source["download_mirror"])
    if repository_url.scheme != "https" or not repository_url.hostname:
        fail("runtime.json.source.repository: valid HTTPS URL required")
    if mirror_url.scheme != "https" or not mirror_url.hostname or mirror_url.username or mirror_url.password:
        fail("runtime.json.source.download_mirror: valid HTTPS URL required")
    if source["package"] != "nodejs-lts":
        fail("runtime.json.source.package: expected nodejs-lts")
    if source["package_version"] != runtime["version"]:
        fail("runtime.json.source.package_version differs from runtime.version")
    if source["package_architecture"] != runtime["architecture"]:
        fail("runtime.json.source.package_architecture differs from runtime.architecture")

    validate_relative_path(
        source.get("package_file"), "runtime.json.source.package_file"
    )
    validate_sha256(
        source.get("package_sha256"), "runtime.json.source.package_sha256"
    )
    expected_package_path = (
        f"pool/main/n/nodejs-lts/nodejs-lts_{source['package_version']}_"
        f"{source['package_architecture']}.deb"
    )
    if source["package_file"] != expected_package_path:
        fail("runtime.json.source.package_file does not match the pinned Node package identity")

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


def validate_patches(document: dict, expected_release: dict) -> None:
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
        if patch.get("upstream_patch_descriptor_sha256") is not None:
            validate_sha256(patch.get("upstream_patch_descriptor_sha256"), f"{label}.upstream_patch_descriptor_sha256")
        if patch.get("upstream_patch_descriptor_path") is not None:
            validate_relative_path(patch.get("upstream_patch_descriptor_path"), f"{label}.upstream_patch_descriptor_path")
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

    blocked_patches = document.get("blocked_patches", [])
    if not isinstance(blocked_patches, list):
        fail("patches.json.blocked_patches: expected array")
    if blocked_patches and expected_release.get("manifest_status") == "complete":
        fail("patches.json: a release with blocked patch operations cannot be complete")
    blocked_ids: set[str] = set()
    for index, raw in enumerate(blocked_patches):
        label = f"patches.json.blocked_patches[{index}]"
        item = require_object(raw, label)
        required = {
            "id", "target_version", "target_commit", "target_file", "base_sha256",
            "base_provenance", "source_descriptor_path", "source_descriptor_sha256", "expected_occurrences",
            "observed_occurrences", "status", "reason",
        }
        if set(item) != required:
            fail(f"{label}: unexpected or missing fields")
        patch_id = require_string(item.get("id"), f"{label}.id")
        if patch_id in blocked_ids or patch_id in {p["id"] for chain in chains.values() for p in chain}:
            fail(f"{label}.id: duplicate patch identifier {patch_id}")
        blocked_ids.add(patch_id)
        if item.get("target_version") != expected_release.get("version") or item.get("target_commit") != expected_release.get("commit"):
            fail(f"{label}: blocked patch target does not match selected release")
        validate_relative_path(item.get("target_file"), f"{label}.target_file")
        validate_relative_path(item.get("source_descriptor_path"), f"{label}.source_descriptor_path")
        validate_sha256(item.get("base_sha256"), f"{label}.base_sha256")
        validate_sha256(item.get("source_descriptor_sha256"), f"{label}.source_descriptor_sha256")
        require_string(item.get("base_provenance"), f"{label}.base_provenance")
        expected = item.get("expected_occurrences")
        observed = item.get("observed_occurrences")
        if not isinstance(expected, int) or isinstance(expected, bool) or expected < 1:
            fail(f"{label}.expected_occurrences: expected positive integer")
        if not isinstance(observed, int) or isinstance(observed, bool) or observed < 0:
            fail(f"{label}.observed_occurrences: expected non-negative integer")
        if observed == expected:
            fail(f"{label}: blocked patch must document an occurrence mismatch")
        if item.get("status") != "blocked_upstream_match_count_mismatch":
            fail(f"{label}.status: unsupported blocked patch status")
        require_string(item.get("reason"), f"{label}.reason")

    superseded_patches = document.get("superseded_upstream_patches", [])
    if not isinstance(superseded_patches, list):
        fail("patches.json.superseded_upstream_patches: expected array")
    superseded_ids: set[str] = set()
    active_by_id = {item.get("id"): item for item in document.get("patches", [])}
    for index, raw in enumerate(superseded_patches):
        label = f"patches.json.superseded_upstream_patches[{index}]"
        item = require_object(raw, label)
        required = {
            "id", "target_version", "target_commit", "target_file", "base_sha256",
            "base_provenance", "source_descriptor_path", "source_descriptor_sha256",
            "expected_occurrences", "observed_occurrences", "status",
            "replacement_patch_id", "reason",
        }
        if set(item) != required:
            fail(f"{label}: unexpected or missing fields")
        patch_id = require_string(item.get("id"), f"{label}.id")
        if patch_id in superseded_ids:
            fail(f"{label}.id: duplicate superseded patch identifier {patch_id}")
        superseded_ids.add(patch_id)
        if item.get("target_version") != expected_release.get("version") or item.get("target_commit") != expected_release.get("commit"):
            fail(f"{label}: superseded patch target does not match selected release")
        validate_relative_path(item.get("target_file"), f"{label}.target_file")
        validate_relative_path(item.get("source_descriptor_path"), f"{label}.source_descriptor_path")
        validate_sha256(item.get("base_sha256"), f"{label}.base_sha256")
        validate_sha256(item.get("source_descriptor_sha256"), f"{label}.source_descriptor_sha256")
        require_string(item.get("base_provenance"), f"{label}.base_provenance")
        expected = item.get("expected_occurrences")
        observed = item.get("observed_occurrences")
        if not isinstance(expected, int) or isinstance(expected, bool) or expected < 1:
            fail(f"{label}.expected_occurrences: expected positive integer")
        if not isinstance(observed, int) or isinstance(observed, bool) or observed < 0:
            fail(f"{label}.observed_occurrences: expected non-negative integer")
        if observed == expected:
            fail(f"{label}: superseded source operation must document an occurrence mismatch")
        if item.get("status") != "superseded_by_release_specific_patch":
            fail(f"{label}.status: unsupported superseded patch status")
        replacement_id = require_string(item.get("replacement_patch_id"), f"{label}.replacement_patch_id")
        replacement_patch = active_by_id.get(replacement_id)
        if replacement_patch is None:
            fail(f"{label}.replacement_patch_id: release-specific replacement patch is missing")
        for field in ("target_version", "target_commit", "target_file", "base_sha256", "base_provenance"):
            expected_value = item[ field ] if field != "target_version" and field != "target_commit" else item[field]
            if replacement_patch.get(field) != expected_value:
                fail(f"{label}: replacement patch {field} differs from superseded observation")
        if (
            replacement_patch.get("upstream_patch_descriptor_path") != item.get("source_descriptor_path")
            or replacement_patch.get("upstream_patch_descriptor_sha256") != item.get("source_descriptor_sha256")
        ):
            fail(f"{label}: replacement patch is not bound to the superseded upstream descriptor")
        require_string(item.get("reason"), f"{label}.reason")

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

    expected_commit = require_string(expected_release.get("commit"), "selected release.commit")
    expected_version = require_string(expected_release.get("version"), "selected release.version")
    if target_commits != {expected_commit} or target_versions != {expected_version}:
        fail(
            "patches.json: patch targets do not match selected server release "
            f"{expected_version} ({expected_commit})"
        )


def validate_bionic_extension_exclusions(document: dict, expected_release: dict) -> None:
    if document.get("profile") != "termux-bionic-aarch64":
        fail("bionic-extension-exclusions.json.profile: unexpected target profile")
    validate_upstream_identity(document, expected_release, "bionic-extension-exclusions.json")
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
    allowed_fields = set(expected) | {"reason", "version", "package_json_sha256"}
    if set(item) - allowed_fields or not (set(expected) | {"reason"}).issubset(item):
        fail("bionic-extension-exclusions.json: unexpected or missing exclusion fields")
    if ("version" in item) != ("package_json_sha256" in item):
        fail("bionic-extension-exclusions.json: version and package_json_sha256 must be pinned together")
    if "version" in item:
        require_string(item.get("version"), "bionic-extension-exclusions.json.exclusions[0].version")
        validate_sha256(item.get("package_json_sha256"), "bionic-extension-exclusions.json.exclusions[0].package_json_sha256")


NATIVE_ARTIFACT_ABIS = {"static-musl", "bionic", "glibc", "linux", "upstream-glibc", "upstream-native"}


def validate_native_artifact_policy(
    document: dict, addons_document: dict, expected_release: dict
) -> None:
    validate_upstream_identity(document, expected_release, "native-artifacts.json")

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



def validate_release_source_evidence(
    evidence: dict,
    release: dict,
    patches_manifest: dict,
    exclusions_manifest: dict,
    native_manifest: dict,
    addons_manifest: dict,
) -> None:
    """Cross-check release-local policies against the read-only upstream evidence."""
    if evidence.get("schema_version") != 1:
        fail("upstream-evidence.json: unsupported schema_version")
    identity = require_object(evidence.get("release"), "upstream-evidence.json.release")
    if identity.get("version") != release.get("version") or identity.get("commit") != release.get("commit"):
        fail("upstream-evidence.json: release identity differs from catalog")

    archive = require_object(identity.get("archive"), "upstream-evidence.json.release.archive")
    if archive.get("declared_archive_sha256") != release.get("archive_sha256"):
        fail("upstream-evidence.json: declared archive digest differs from release catalog")
    archive_status = release.get("archive_sha256_status")
    observed_archive = archive.get("observed_archive_sha256")
    if archive_status == "verified":
        # The read-only evidence collector records a matching digest as "match".
        # Keep that source value intact instead of rewriting the evidence artifact.
        if observed_archive != release.get("archive_sha256") or archive.get("status") != "match":
            fail("upstream-evidence.json: verified archive digest lacks matching collector evidence")
    elif archive_status == "declared_unverified":
        if observed_archive is not None or archive.get("status") != "not_recomputed_no_archive_supplied":
            fail("upstream-evidence.json: archive verification state conflicts with catalog")

    inventory = require_list(evidence, "elf_inventory", "upstream-evidence.json")
    count = evidence.get("elf_inventory_count")
    if not isinstance(count, int) or isinstance(count, bool) or count != len(inventory):
        fail("upstream-evidence.json.elf_inventory_count: count differs from inventory")
    observed_by_path: dict[str, dict] = {}
    for index, raw in enumerate(inventory):
        label = f"upstream-evidence.json.elf_inventory[{index}]"
        item = require_object(raw, label)
        path = require_string(item.get("path"), f"{label}.path")
        validate_relative_path(path, f"{label}.path")
        if path in observed_by_path:
            fail(f"{label}.path: duplicate ELF path {path}")
        validate_sha256(item.get("sha256"), f"{label}.sha256")
        if item.get("arch") not in {"aarch64", "x86_64"}:
            fail(f"{label}.arch: unsupported architecture")
        observed_by_path[path] = item

    native_evidence = require_object(native_manifest.get("upstream_evidence"), "native-artifacts.json.upstream_evidence")
    if native_evidence.get("file") != release.get("source_evidence"):
        fail("native-artifacts.json evidence path differs from server release catalog")
    validate_sha256(native_evidence.get("sha256"), "native-artifacts.json.upstream_evidence.sha256")
    evidence_file = ROOT / release["source_evidence"]
    if hashlib.sha256(evidence_file.read_bytes()).hexdigest() != native_evidence["sha256"]:
        fail("native-artifacts.json upstream evidence file digest mismatch")
    if native_evidence.get("elf_inventory_count") != count:
        fail("native-artifacts.json ELF inventory count differs from upstream evidence")

    policy_entries = require_list(native_manifest, "artifacts", "native-artifacts.json")
    policy_by_path: dict[str, dict] = {}
    for index, raw in enumerate(policy_entries):
        label = f"native-artifacts.json.artifacts[{index}]"
        item = require_object(raw, label)
        path = require_string(item.get("path"), f"{label}.path")
        if path in policy_by_path:
            fail(f"{label}.path: duplicate policy path")
        policy_by_path[path] = item
    if set(policy_by_path) != set(observed_by_path):
        missing = sorted(set(observed_by_path) - set(policy_by_path))
        extra = sorted(set(policy_by_path) - set(observed_by_path))
        fail(f"native-artifacts.json paths differ from upstream ELF inventory: missing={missing}, extra={extra}")
    for path, observed in observed_by_path.items():
        policy = policy_by_path[path]
        if policy.get("arch") != observed["arch"]:
            fail(f"native-artifacts.json architecture differs from upstream evidence for {path}")
        if policy.get("upstream_sha256") != observed["sha256"]:
            fail(f"native-artifacts.json upstream SHA-256 differs from evidence for {path}")
        if policy.get("disposition") == "replace":
            replacement = require_object(policy.get("replacement"), f"native-artifacts.json replacement for {path}")
            if replacement.get("upstream_sha256") != observed["sha256"]:
                fail(f"native-artifacts.json replacement source SHA-256 differs from evidence for {path}")

    addon_metadata = require_object(evidence.get("addon_package_metadata"), "upstream-evidence.json.addon_package_metadata")
    addons = require_list(addons_manifest, "addons", "addons.json")
    expected_addons = {item.get("name"): item.get("version") for item in addons if isinstance(item, dict)}
    if set(addon_metadata) != set(expected_addons):
        fail("upstream-evidence.json addon package set differs from shared addons manifest")
    for name, metadata in addon_metadata.items():
        label = f"upstream-evidence.json.addon_package_metadata.{name}"
        item = require_object(metadata, label)
        if item.get("version") != expected_addons[name]:
            fail(f"{label}.version differs from shared addons manifest")
        validate_sha256(item.get("package_json_sha256"), f"{label}.package_json_sha256")

    extension = require_object(evidence.get("copilot_extension"), "upstream-evidence.json.copilot_extension")
    exclusion_items = require_list(exclusions_manifest, "exclusions", "bionic-extension-exclusions.json")
    if len(exclusion_items) != 1:
        fail("bionic-extension-exclusions.json: expected one item for evidence comparison")
    exclusion = exclusion_items[0]
    for field in ("publisher", "name", "version", "package_json_sha256"):
        if exclusion.get(field) != extension.get(field):
            fail(f"bionic-extension-exclusions.json {field} differs from upstream evidence")

    patch_observations = require_list(evidence, "patch_chains", "upstream-evidence.json")
    active = {item.get("id"): item for item in patches_manifest.get("patches", [])}
    blocked = {item.get("id"): item for item in patches_manifest.get("blocked_patches", [])}
    superseded = {item.get("id"): item for item in patches_manifest.get("superseded_upstream_patches", [])}
    if len(patch_observations) != len(active) + len(blocked):
        fail("patches.json does not account for every observed upstream patch operation")
    for observed in patch_observations:
        descriptor_rel = require_string(observed.get("descriptor_path"), "upstream-evidence.json.patch_chains.descriptor_path")
        validate_relative_path(descriptor_rel, "upstream-evidence.json.patch_chains.descriptor_path")
        descriptor_path = ROOT / descriptor_rel
        try:
            descriptor_real = descriptor_path.resolve(strict=True)
            descriptor_real.relative_to((ROOT / "dependencies/patches").resolve(strict=True))
        except (OSError, ValueError) as error:
            fail(f"upstream patch descriptor path is missing or unsafe: {descriptor_rel} ({error})")
        if hashlib.sha256(descriptor_real.read_bytes()).hexdigest() != observed.get("descriptor_sha256"):
            fail(f"upstream patch descriptor digest differs from source evidence: {descriptor_rel}")
        patch_id = observed.get("id")
        if observed.get("status") == "applicable_in_memory":
            patch = active.get(patch_id)
            if patch is None:
                fail(f"patches.json is missing applicable upstream patch {patch_id}")
            if (
                patch.get("upstream_patch_descriptor_sha256") != observed.get("descriptor_sha256")
                or patch.get("upstream_patch_descriptor_path") != observed.get("descriptor_path")
                or patch.get("base_sha256") != observed.get("observed_source_sha256")
                or patch.get("result_sha256") != observed.get("observed_result_sha256")
                or patch.get("target_file") != observed.get("target_file")
            ):
                fail(f"patches.json does not match observed patch chain {patch_id}")
        else:
            item = blocked.get(patch_id)
            if item is not None:
                if (
                    item.get("source_descriptor_path") != observed.get("descriptor_path")
                    or item.get("source_descriptor_sha256") != observed.get("descriptor_sha256")
                    or item.get("base_sha256") != observed.get("observed_source_sha256")
                    or item.get("expected_occurrences") != observed.get("expected_occurrences")
                    or item.get("observed_occurrences") != observed.get("find_occurrences")
                ):
                    fail(f"patches.json blocked record differs from upstream observation {patch_id}")
                continue
            item = superseded.get(patch_id)
            if item is None:
                fail(f"patches.json does not record blocked or superseded upstream patch {patch_id}")
            replacement = active.get(item.get("replacement_patch_id"))
            if replacement is None:
                fail(f"patches.json superseded upstream patch {patch_id} has no active replacement")
            if (
                item.get("source_descriptor_path") != observed.get("descriptor_path")
                or item.get("source_descriptor_sha256") != observed.get("descriptor_sha256")
                or item.get("base_sha256") != observed.get("observed_source_sha256")
                or item.get("expected_occurrences") != observed.get("expected_occurrences")
                or item.get("observed_occurrences") != observed.get("find_occurrences")
                or item.get("target_file") != observed.get("target_file")
                or replacement.get("target_file") != observed.get("target_file")
                or replacement.get("base_sha256") != observed.get("observed_source_sha256")
            ):
                fail(f"patches.json superseded record differs from upstream observation {patch_id}")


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
    validate_toolchain(documents["ci/toolchain.lock.json"])

    runtime_doc = documents["runtime/manifest/runtime.json"]
    toolchain = documents["ci/toolchain.lock.json"]
    if runtime_doc["runtime"]["version"] != toolchain["termux_packages"]["nodejs-lts"]:
        fail("runtime Node version differs from the pinned Termux nodejs-lts package")

    releases = validate_server_releases(
        documents["runtime/manifest/server-releases.json"],
        runtime_version=runtime_doc["runtime"]["version"],
    )
    release_catalog = documents["runtime/manifest/server-releases.json"]
    default_release = releases[release_catalog["default_release"]]
    if toolchain["server_archive"].get("sha256") != default_release["archive_sha256"]:
        fail(
            "toolchain.lock.json.server_archive.sha256 differs from the default "
            "server release archive pin"
        )

    validated_release_manifests = 0
    for release in releases.values():
        manifest_documents = {
            key: load_json(relative_path)
            for key, relative_path in release["manifests"].items()
        }
        validate_patches(manifest_documents["patches"], release)
        validate_bionic_extension_exclusions(
            manifest_documents["extension_exclusions"], release
        )
        validate_native_artifact_policy(
            manifest_documents["native_artifacts"],
            documents["runtime/manifest/addons.json"],
            release,
        )
        if release.get("source_evidence"):
            evidence_document = load_json(release["source_evidence"])
            validate_release_source_evidence(
                evidence_document,
                release,
                manifest_documents["patches"],
                manifest_documents["extension_exclusions"],
                manifest_documents["native_artifacts"],
                documents["runtime/manifest/addons.json"],
            )
        validated_release_manifests += len(release["manifests"])

    for item in runtime_doc["runtime_package_inputs"]:
        if item["package"] in toolchain["termux_packages"] and item["version"] != toolchain["termux_packages"][item["package"]]:
            fail(f"runtime package input version differs from toolchain lock: {item['package']}")
    if "getconf" not in runtime_doc["external_termux_dependencies"]:
        fail("runtime.json: getconf is required by the Remote-SSH bootstrap and must be a package dependency")
    if toolchain["termux_packages"].get("getconf") != "0.6-1":
        fail("toolchain.lock.json: getconf must be pinned to the reviewed Termux package version 0.6-1")

    print(f"Validated {len(FILES) + validated_release_manifests} JSON manifests.")
    print(
        "Server release catalog: "
        f"{len(releases)} release(s), default={release_catalog['default_release']}, "
        f"complete={sum(item['manifest_status'] == 'complete' for item in releases.values())}, "
        f"pending={sum(item['manifest_status'] == 'pending' for item in releases.values())}."
    )
    print("Git commits and npm SHA-512 integrity metadata: valid.")
    print("Runtime, addon, release-bound patch, extension exclusion and native release-gate structures: valid.")
    print("No downloads, builds or device tests performed.")


if __name__ == "__main__":
    try:
        validate()
    except (OSError, json.JSONDecodeError, ValueError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        raise SystemExit(1)
