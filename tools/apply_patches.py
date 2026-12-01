#!/usr/bin/env python3
"""Apply manifest-pinned exact-byte patches into a separate staging directory.

This tool never writes to the supplied server tree. It stages only the patched
files under their original relative paths. The source server must expose its
identity in product.json (version and commit).
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import sys
import tempfile
from pathlib import Path, PurePosixPath
from typing import Any

HEX_SHA256 = re.compile(r"^[0-9a-f]{64}$")


class PatchError(Exception):
    """An input or patch contract violation."""


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def read_json(path: Path, label: str) -> dict[str, Any]:
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise PatchError(f"cannot read {label}: {exc}") from exc
    if not isinstance(value, dict):
        raise PatchError(f"{label} must contain a JSON object")
    return value


def require_string(obj: dict[str, Any], key: str, label: str) -> str:
    value = obj.get(key)
    if not isinstance(value, str) or not value:
        raise PatchError(f"{label}.{key} must be a non-empty string")
    return value


def safe_relative_path(value: str, label: str) -> Path:
    # Manifest paths are POSIX paths regardless of host platform.
    p = PurePosixPath(value)
    if p.is_absolute() or not p.parts or any(part in ("", ".", "..") for part in p.parts):
        raise PatchError(f"{label} is not a safe relative path: {value!r}")
    if "\\" in value or "\x00" in value:
        raise PatchError(f"{label} contains an invalid path character")
    return Path(*p.parts)


def require_hash(value: Any, label: str) -> str:
    if not isinstance(value, str) or not HEX_SHA256.fullmatch(value):
        raise PatchError(f"{label} must be a lowercase SHA-256 hex digest")
    return value


def load_patch_plan(manifest_path: Path, patch_dir: Path, repo_root: Path) -> list[dict[str, Any]]:
    manifest = read_json(manifest_path, "patch manifest")
    if manifest.get("schema_version") != 1:
        raise PatchError("unsupported patch manifest schema version")
    entries = manifest.get("patches")
    if not isinstance(entries, list) or not entries:
        raise PatchError("patch manifest must contain a non-empty 'patches' array")

    plan: list[dict[str, Any]] = []
    seen_ids: set[str] = set()
    for index, entry in enumerate(entries):
        label = f"patches[{index}]"
        if not isinstance(entry, dict):
            raise PatchError(f"{label} must be an object")
        patch_id = require_string(entry, "id", label)
        if patch_id in seen_ids:
            raise PatchError(f"duplicate patch id: {patch_id}")
        seen_ids.add(patch_id)

        descriptor_rel = safe_relative_path(require_string(entry, "file", label), f"{label}.file")
        descriptor_path = repo_root / descriptor_rel
        try:
            descriptor_path.resolve(strict=True).relative_to(patch_dir.resolve(strict=True))
        except (OSError, ValueError) as exc:
            raise PatchError(f"descriptor path is outside --patch-dir: {descriptor_rel.as_posix()}") from exc
        if descriptor_path.is_symlink() or not descriptor_path.is_file():
            raise PatchError(f"patch descriptor is missing or is a symlink: {descriptor_path}")
        descriptor_bytes = descriptor_path.read_bytes()
        descriptor_hash = require_hash(entry.get("sha256"), f"{label}.sha256")
        if sha256(descriptor_bytes) != descriptor_hash:
            raise PatchError(f"descriptor hash mismatch: {descriptor_rel.as_posix()}")
        descriptor = json.loads(descriptor_bytes.decode("utf-8"))
        if not isinstance(descriptor, dict):
            raise PatchError(f"descriptor must be a JSON object: {descriptor_rel}")
        if descriptor.get("schema_version") != 1:
            raise PatchError(f"unsupported descriptor schema version: {descriptor_rel}")
        if descriptor.get("id") != patch_id:
            raise PatchError(f"manifest/descriptor id mismatch: {patch_id}")

        patch_target = descriptor.get("target")
        if not isinstance(patch_target, dict):
            raise PatchError(f"{patch_id}.target must be an object")
        product = require_string(patch_target, "product", patch_id + ".target")
        version = require_string(patch_target, "version", patch_id + ".target")
        commit = require_string(patch_target, "commit", patch_id + ".target")
        target_file = safe_relative_path(require_string(descriptor, "target_file", patch_id), patch_id + ".target_file")
        target_key = target_file.as_posix()
        if descriptor.get("operation") != "exact_byte_replacement":
            raise PatchError(f"unsupported operation in {patch_id}")
        source_hash = require_hash(descriptor.get("expected_source_sha256"), patch_id + ".expected_source_sha256")
        result_hash = require_hash(descriptor.get("expected_result_sha256"), patch_id + ".expected_result_sha256")
        occurrences = descriptor.get("expected_occurrences")
        if not isinstance(occurrences, int) or isinstance(occurrences, bool) or occurrences < 1:
            raise PatchError(f"{patch_id}.expected_occurrences must be a positive integer")
        find = require_string(descriptor, "find", patch_id).encode("utf-8")
        replace = require_string(descriptor, "replace", patch_id).encode("utf-8")
        if find == replace:
            raise PatchError(f"{patch_id}: find and replace must differ")
        provenance = descriptor.get("base_provenance")
        if not isinstance(provenance, str) or not provenance:
            raise PatchError(f"{patch_id}.base_provenance must be a non-empty string")
        manifest_values = {
            "target_commit": commit,
            "target_version": version,
            "target_file": target_key,
            "base_sha256": source_hash,
            "result_sha256": result_hash,
            "base_provenance": provenance,
        }
        for field, expected_value in manifest_values.items():
            if entry.get(field) != expected_value:
                raise PatchError(f"manifest/descriptor {field} mismatch: {patch_id}")
        plan.append({
            "id": patch_id, "product": product, "version": version, "commit": commit,
            "target": target_file, "source_hash": source_hash, "result_hash": result_hash,
            "occurrences": occurrences, "find": find, "replace": replace,
            "base_provenance": provenance,
        })
    return plan


def regular_file_beneath(root: Path, relative: Path, label: str) -> Path:
    candidate = root
    for part in relative.parts:
        candidate = candidate / part
        if candidate.is_symlink():
            raise PatchError(f"{label} contains a symlink component: {relative.as_posix()}")
    try:
        candidate.resolve(strict=True).relative_to(root.resolve(strict=True))
    except (OSError, ValueError) as exc:
        raise PatchError(f"{label} escapes its root or is unavailable: {relative.as_posix()}") from exc
    if not candidate.is_file():
        raise PatchError(f"{label} is not a regular file: {relative.as_posix()}")
    return candidate


def verify_server_identity(server_root: Path, plan: list[dict[str, Any]]) -> None:
    product_path = server_root / "product.json"
    if product_path.is_symlink() or not product_path.is_file():
        raise PatchError("server root must contain a regular product.json")
    product = read_json(product_path, "server product.json")
    version = require_string(product, "version", "product.json")
    commit = require_string(product, "commit", "product.json")
    expected = {(p["product"], p["version"], p["commit"]) for p in plan}
    if len(expected) != 1:
        raise PatchError("patch descriptors disagree about target product identity")
    target_product, target_version, target_commit = next(iter(expected))
    if target_product != "VS Code Server":
        raise PatchError(f"unsupported target product: {target_product}")
    if version != target_version or commit.lower() != target_commit.lower():
        raise PatchError(
            "server identity mismatch: "
            f"found version={version!r}, commit={commit!r}; "
            f"expected version={target_version!r}, commit={target_commit!r}"
        )


def build_outputs(server_root: Path, plan: list[dict[str, Any]]) -> dict[Path, bytes]:
    outputs: dict[Path, bytes] = {}
    groups: dict[Path, list[dict[str, Any]]] = {}
    for patch in plan:
        groups.setdefault(patch["target"], []).append(patch)

    for rel, patches in groups.items():
        source = regular_file_beneath(server_root, rel, "server target")
        current = source.read_bytes()
        final_hash = patches[-1]["result_hash"]
        if sha256(current) == final_hash:
            outputs[rel] = current
            print(f"ALREADY-PATCHED {rel.as_posix()}")
            continue

        for patch in patches:
            actual_hash = sha256(current)
            if actual_hash == patch["result_hash"]:
                print(f"ALREADY-PATCHED {patch['id']} ({rel.as_posix()})")
                continue
            if actual_hash != patch["source_hash"]:
                raise PatchError(
                    f"source hash mismatch for {patch['id']} ({rel}): "
                    f"expected {patch['source_hash']}, got {actual_hash}"
                )
            count = current.count(patch["find"])
            if count != patch["occurrences"]:
                raise PatchError(
                    f"occurrence mismatch for {patch['id']} ({rel}): "
                    f"expected {patch['occurrences']}, got {count}"
                )
            result = current.replace(patch["find"], patch["replace"])
            result_hash = sha256(result)
            if result_hash != patch["result_hash"]:
                raise PatchError(
                    f"result hash mismatch for {patch['id']} ({rel}): "
                    f"expected {patch['result_hash']}, got {result_hash}"
                )
            current = result
            print(f"PATCHED {patch['id']} ({rel.as_posix()})")
        outputs[rel] = current
    return outputs


def verify_final_outputs(server_root: Path, plan: list[dict[str, Any]]) -> None:
    """Verify already-patched targets without changing the server tree."""
    groups: dict[Path, list[dict[str, Any]]] = {}
    for patch in plan:
        groups.setdefault(patch["target"], []).append(patch)

    for rel, patches in groups.items():
        for previous, current in zip(patches, patches[1:]):
            if current["source_hash"] != previous["result_hash"]:
                raise PatchError(
                    f"broken patch chain for {rel}: {current['id']} expects "
                    f"{current['source_hash']}, previous patch {previous['id']} produces "
                    f"{previous['result_hash']}"
                )
        target = regular_file_beneath(server_root, rel, "server target")
        actual = sha256(target.read_bytes())
        expected = patches[-1]["result_hash"]
        if actual != expected:
            raise PatchError(
                f"final patched file hash mismatch for {rel}: "
                f"expected {expected}, got {actual}"
            )
        print(f"PATCH_CHAIN_VERIFIED {rel.as_posix()} patches={len(patches)} sha256={actual}")


def stage_atomically(staging: Path, outputs: dict[Path, bytes]) -> None:
    staging = staging.absolute()
    if staging.exists() or staging.is_symlink():
        raise PatchError(f"staging path already exists; refusing to overwrite: {staging}")
    staging.parent.mkdir(parents=True, exist_ok=True)
    temp = Path(tempfile.mkdtemp(prefix=f".{staging.name}.tmp-", dir=staging.parent))
    try:
        for rel, content in outputs.items():
            destination = temp / rel
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(content)
        # Publish only after every output has been written successfully.
        os.replace(temp, staging)
    except Exception:
        shutil.rmtree(temp, ignore_errors=True)
        raise


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--server-root", required=True, type=Path, help="VS Code Server root; read-only input")
    parser.add_argument("--manifest", type=Path, default=Path("runtime/manifest/patches.json"))
    parser.add_argument("--patch-dir", type=Path, default=Path("dependencies/patches"))
    parser.add_argument("--repo-root", type=Path, default=Path("."), help="repository root for manifest-relative descriptor paths")
    parser.add_argument("--staging-dir", type=Path, help="new output directory; must not exist")
    parser.add_argument("--verify-final", action="store_true", help="verify final hashes of already-patched targets without writing")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        server_root = args.server_root.resolve(strict=True)
        if not server_root.is_dir():
            raise PatchError("--server-root must be a directory")
        manifest = args.manifest.resolve(strict=True)
        patch_dir = args.patch_dir.resolve(strict=True)
        repo_root = args.repo_root.resolve(strict=True)
        if not repo_root.is_dir():
            raise PatchError("--repo-root must be a directory")
        if not patch_dir.is_dir():
            raise PatchError("--patch-dir must be a directory")
        if args.verify_final and args.staging_dir is not None:
            raise PatchError("--verify-final cannot be combined with --staging-dir")
        if not args.verify_final and args.staging_dir is None:
            raise PatchError("--staging-dir is required unless --verify-final is selected")
        plan = load_patch_plan(manifest, patch_dir, repo_root)
        verify_server_identity(server_root, plan)
        if args.verify_final:
            verify_final_outputs(server_root, plan)
            print("PASS: all patched targets match the final result hash in each patch chain")
            return 0
        outputs = build_outputs(server_root, plan)
        stage_atomically(args.staging_dir, outputs)
        print(f"Staging created: {args.staging_dir.absolute()}")
        print("Note: staged output contains patched target files only, not a complete server installation.")
        if any(p["base_provenance"] != "verified_upstream" and not p["base_provenance"].startswith("verified_prior_patch:") for p in plan):
            print("WARNING: at least one patch base has unverified provenance.", file=sys.stderr)
        return 0
    except (PatchError, OSError, UnicodeError, json.JSONDecodeError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
