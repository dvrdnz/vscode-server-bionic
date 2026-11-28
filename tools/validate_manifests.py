#!/usr/bin/env python3
"""Validate repository dependency and runtime manifests without fetching."""

from __future__ import annotations

import base64
import binascii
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

    for index, raw in enumerate(
        require_list(document, "bundled_libraries", "runtime.json")
    ):
        label = f"runtime.json.bundled_libraries[{index}]"
        library = require_object(raw, label)

        require_string(library.get("name"), f"{label}.name")
        require_string(library.get("status"), f"{label}.status")
        validate_sha256(library.get("sha256"), f"{label}.sha256")

    for index, raw in enumerate(
        require_list(document, "external_termux_dependencies", "runtime.json")
    ):
        label = f"runtime.json.external_termux_dependencies[{index}]"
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
        validate_sha256(addon.get("sha256"), f"{label}.sha256")

        require_string(addon.get("artifact_kind"), f"{label}.artifact_kind")
        require_string(addon.get("status"), f"{label}.status")

        source_type = require_string(
            addon.get("source_type"), f"{label}.source_type"
        )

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


def validate_patches(document: dict) -> None:
    for index, raw in enumerate(
        require_list(document, "patches", "patches.json")
    ):
        label = f"patches.json.patches[{index}]"
        patch = require_object(raw, label)

        for field in ("id", "target"):
            require_string(patch.get(field), f"{label}.{field}")

        validate_relative_path(patch.get("file"), f"{label}.file")
        validate_sha256(patch.get("sha256"), f"{label}.sha256")


def validate() -> None:
    documents = {
        name: load_json(name)
        for name in FILES
    }

    lock = validate_lock(documents["dependencies/upstream.lock.json"])

    validate_runtime(documents["runtime/manifest/runtime.json"])
    validate_addons(documents["runtime/manifest/addons.json"], lock)
    validate_patches(documents["runtime/manifest/patches.json"])

    print(f"Validated {len(FILES)} JSON manifests.")
    print("Git commits and npm SHA-512 integrity metadata: valid.")
    print("Runtime, addon and patch structures: valid.")
    print("No downloads, builds or device tests performed.")


if __name__ == "__main__":
    try:
        validate()
    except (OSError, json.JSONDecodeError, ValueError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        raise SystemExit(1)
