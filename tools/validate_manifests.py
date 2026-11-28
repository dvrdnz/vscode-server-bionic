#!/usr/bin/env python3
"""Validate repository lock and runtime manifests without fetching dependencies."""

from __future__ import annotations

import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FILES = (
    "dependencies/upstream.lock.json",
    "runtime/manifest/runtime.json",
    "runtime/manifest/addons.json",
    "runtime/manifest/patches.json",
)
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
COMMIT_RE = re.compile(r"^[0-9a-f]{40}$")


def load_json(relative: str) -> dict:
    path = ROOT / relative
    with path.open("r", encoding="utf-8") as handle:
        value = json.load(handle)
    if not isinstance(value, dict):
        raise ValueError(f"{relative}: top-level value must be an object")
    if value.get("schema_version") != 1:
        raise ValueError(f"{relative}: unsupported or missing schema_version")
    return value


def require_list(document: dict, key: str, source: str) -> list:
    value = document.get(key)
    if not isinstance(value, list):
        raise ValueError(f"{source}: {key} must be an array")
    return value


def validate() -> None:
    docs = {name: load_json(name) for name in FILES}

    lock = docs["dependencies/upstream.lock.json"]
    for index, dependency in enumerate(require_list(lock, "dependencies", "upstream.lock.json")):
        label = f"upstream.lock.json dependencies[{index}]"
        for field in ("name", "version", "repository", "commit"):
            if not isinstance(dependency.get(field), str) or not dependency[field]:
                raise ValueError(f"{label}: {field} must be a non-empty string")
        if not COMMIT_RE.fullmatch(dependency["commit"]):
            raise ValueError(f"{label}: commit must be a full 40-character lowercase SHA")
        patches = dependency.get("patches", [])
        if not isinstance(patches, list) or not all(isinstance(item, str) for item in patches):
            raise ValueError(f"{label}: patches must be an array of strings")

    runtime = docs["runtime/manifest/runtime.json"]
    runtime_data = runtime.get("runtime")
    if not isinstance(runtime_data, dict):
        raise ValueError("runtime.json: runtime must be an object")
    digest = runtime_data.get("sha256")
    if digest is not None and not SHA256_RE.fullmatch(digest):
        raise ValueError("runtime.json: runtime.sha256 must be 64 lowercase hex characters")
    artifact = runtime_data.get("artifact")
    if artifact is not None and (not isinstance(artifact, str) or artifact.startswith("/") or ".." in Path(artifact).parts):
        raise ValueError("runtime.json: runtime.artifact must be a safe relative path")
    require_list(runtime, "bundled_libraries", "runtime.json")
    require_list(runtime, "external_termux_dependencies", "runtime.json")

    addons = docs["runtime/manifest/addons.json"]
    for index, addon in enumerate(require_list(addons, "addons", "addons.json")):
        label = f"addons.json addons[{index}]"
        for field in ("name", "version", "artifact", "sha256"):
            if not isinstance(addon.get(field), str) or not addon[field]:
                raise ValueError(f"{label}: {field} must be a non-empty string")
        if not SHA256_RE.fullmatch(addon["sha256"]):
            raise ValueError(f"{label}: sha256 must be 64 lowercase hex characters")
        artifact = Path(addon["artifact"])
        if artifact.is_absolute() or ".." in artifact.parts:
            raise ValueError(f"{label}: artifact must be a safe relative path")

    patches = docs["runtime/manifest/patches.json"]
    for index, patch in enumerate(require_list(patches, "patches", "patches.json")):
        label = f"patches.json patches[{index}]"
        for field in ("id", "target", "file", "sha256"):
            if not isinstance(patch.get(field), str) or not patch[field]:
                raise ValueError(f"{label}: {field} must be a non-empty string")
        if not SHA256_RE.fullmatch(patch["sha256"]):
            raise ValueError(f"{label}: sha256 must be 64 lowercase hex characters")
        patch_path = Path(patch["file"])
        if patch_path.is_absolute() or ".." in patch_path.parts:
            raise ValueError(f"{label}: file must be a safe relative path")

    print(f"Validated {len(FILES)} JSON manifests.")
    print("No dependency downloads, builds, or device tests were performed.")


if __name__ == "__main__":
    try:
        validate()
    except (OSError, json.JSONDecodeError, ValueError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        raise SystemExit(1)
