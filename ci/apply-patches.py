#!/usr/bin/env python3
"""Apply manifest-pinned byte patches and reject every unexpected input."""
from __future__ import annotations
import hashlib
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
SERVER = pathlib.Path(sys.argv[1]).resolve()


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def safe_target(rel: str) -> pathlib.Path:
    p = pathlib.PurePosixPath(rel)
    if p.is_absolute() or ".." in p.parts:
        raise SystemExit(f"unsafe patch target: {rel}")
    target = (SERVER / pathlib.Path(*p.parts)).resolve()
    if SERVER not in target.parents:
        raise SystemExit(f"patch target escapes server root: {rel}")
    return target


def main() -> None:
    manifest = json.loads((ROOT / "runtime/manifest/patches.json").read_text())
    commits = {item.get("target_commit") for item in manifest["patches"]}
    versions = {item.get("target_version") for item in manifest["patches"]}
    if len(commits) != 1 or len(versions) != 1:
        raise SystemExit("patch manifest must pin exactly one server commit and version")
    expected_commit = next(iter(commits))
    expected_version = next(iter(versions))
    product = json.loads((SERVER / "product.json").read_text())
    if product.get("commit") != expected_commit or product.get("version") != expected_version:
        raise SystemExit(
            f"server identity mismatch: expected {expected_version}/{expected_commit}, "
            f"got {product.get('version')!r}/{product.get('commit')!r}"
        )

    for item in manifest["patches"]:
        descriptor_path = ROOT / item["file"]
        descriptor_bytes = descriptor_path.read_bytes()
        if sha(descriptor_bytes) != item["sha256"]:
            raise SystemExit(f"descriptor hash mismatch: {item['id']}")
        descriptor = json.loads(descriptor_bytes)
        if descriptor["target"]["commit"] != expected_commit:
            raise SystemExit(f"descriptor commit mismatch: {item['id']}")
        if item.get("target_commit") != descriptor["target"]["commit"]:
            raise SystemExit(f"manifest/descriptor commit mismatch: {item['id']}")
        if item.get("target_file") != descriptor["target_file"]:
            raise SystemExit(f"manifest/descriptor target path mismatch: {item['id']}")
        if item.get("base_sha256") != descriptor["expected_source_sha256"]:
            raise SystemExit(f"manifest/descriptor source hash mismatch: {item['id']}")
        if item.get("result_sha256") != descriptor["expected_result_sha256"]:
            raise SystemExit(f"manifest/descriptor result hash mismatch: {item['id']}")
        target = safe_target(descriptor["target_file"])
        original = target.read_bytes()
        actual_source = sha(original)
        expected_source = descriptor["expected_source_sha256"]
        if actual_source != expected_source:
            raise SystemExit(
                f"{item['id']}: upstream source hash mismatch; "
                f"expected {expected_source}, got {actual_source}. "
                "No patch was applied."
            )
        needle = descriptor["find"].encode("utf-8")
        replacement = descriptor["replace"].encode("utf-8")
        count = original.count(needle)
        if count != descriptor["expected_occurrences"]:
            raise SystemExit(
                f"{item['id']}: expected {descriptor['expected_occurrences']} "
                f"occurrences, found {count}"
            )
        patched = original.replace(needle, replacement)
        actual_result = sha(patched)
        expected_result = descriptor["expected_result_sha256"]
        if actual_result != expected_result:
            raise SystemExit(
                f"{item['id']}: result hash mismatch; "
                f"expected {expected_result}, got {actual_result}"
            )
        target.write_bytes(patched)
        print(f"PATCH_OK {item['id']} {actual_source} -> {actual_result}")


if __name__ == "__main__":
    main()
