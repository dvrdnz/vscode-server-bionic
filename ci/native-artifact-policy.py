#!/usr/bin/env python3
"""Fail-closed inventory and application of the upstream native ELF policy."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import struct
import sys
from pathlib import Path

from bionic_extension_exclusions import load_manifest as load_exclusions_manifest, verify_exclusions

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_POLICY = ROOT / "runtime/manifest/native-artifacts.json"


def fail(message: str) -> None:
    raise SystemExit(f"ERROR: native artifact policy: {message}")


def elf_arch(path: Path) -> str:
    try:
        with path.open("rb") as stream:
            header = stream.read(20)
    except OSError as exc:
        fail(f"cannot read ELF {path}: {exc}")
    if len(header) < 20 or header[:4] != b"\x7fELF":
        fail(f"policy path is not an ELF file: {path}")
    if header[4] != 2 or header[5] != 1:
        fail(f"unsupported ELF class/endianness at {path}")
    machine = struct.unpack_from("<H", header, 18)[0]
    return {183: "aarch64", 62: "x86_64"}.get(machine, f"machine-{machine}")


def load_policy(path: Path) -> tuple[dict, dict[str, dict]]:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        fail(f"cannot read {path}: {exc}")
    if data.get("schema_version") != 1:
        fail("unsupported schema_version")
    if data.get("upstream", {}).get("version") != "1.148.0":
        fail("unexpected upstream version")
    if data.get("upstream", {}).get("commit") != "661626d0e72f97806550790a98fb87116c9db825":
        fail("unexpected upstream commit")
    gate = data.get("release_gate")
    if not isinstance(gate, dict) or gate.get("unknown_artifacts_block") is not True:
        fail("release_gate.unknown_artifacts_block must be true")
    blocking = gate.get("blocking_dispositions")
    if not isinstance(blocking, list) or not {"unresolved", "conditional"}.issubset(blocking):
        fail("release gate must block unresolved and conditional artifacts")
    artifacts = data.get("artifacts")
    if not isinstance(artifacts, list) or not artifacts:
        fail("artifacts must be a non-empty list")
    entries: dict[str, dict] = {}
    for item in artifacts:
        if not isinstance(item, dict):
            fail("artifact entry is not an object")
        required = ("path", "format", "arch", "abi", "disposition", "consumer", "evidence")
        if any(not isinstance(item.get(k), str) or not item[k].strip() for k in required):
            fail(f"artifact has missing/invalid required fields: {item!r}")
        rel = Path(item["path"])
        if rel.is_absolute() or ".." in rel.parts or item["path"] in entries:
            fail(f"unsafe or duplicate artifact path: {item['path']}")
        if item["format"] != "elf":
            fail(f"unsupported format for {item['path']}: {item['format']}")
        if item["disposition"] not in {"keep", "replace", "remove", "conditional", "unresolved"}:
            fail(f"invalid disposition for {item['path']}")
        if item["disposition"] == "replace":
            replacement = item.get("replacement")
            if not isinstance(replacement, dict):
                fail(f"replace requires a structured replacement object: {item['path']}")
            replacement_path = replacement.get("path")
            upstream_sha256 = replacement.get("upstream_sha256")
            if not isinstance(replacement_path, str) or not replacement_path.strip():
                fail(f"replacement.path is required: {item['path']}")
            candidate = Path(replacement_path)
            if candidate.is_absolute() or ".." in candidate.parts:
                fail(f"unsafe replacement path: {replacement_path}")
            if not isinstance(upstream_sha256, str) or len(upstream_sha256) != 64 or any(c not in "0123456789abcdef" for c in upstream_sha256):
                fail(f"replacement.upstream_sha256 must be lowercase SHA-256: {item['path']}")
        entries[item["path"]] = item
    return data, entries


def inventory(root: Path) -> dict[str, Path]:
    found: dict[str, Path] = {}
    for directory, dirs, files in os.walk(root, followlinks=False):
        dirs[:] = [d for d in dirs if not (Path(directory) / d).is_symlink()]
        for name in files:
            path = Path(directory) / name
            try:
                if path.is_symlink():
                    # Upstream inventory contains regular ELF files only; symlink targets
                    # are not separate artifacts and are checked by the later payload audit.
                    continue
                with path.open("rb") as stream:
                    if stream.read(4) == b"\x7fELF":
                        found[path.relative_to(root).as_posix()] = path
            except OSError as exc:
                fail(f"cannot inspect {path}: {exc}")
    return found


def is_elf(path: Path) -> bool:
    try:
        with path.open("rb") as stream:
            return stream.read(4) == b"\x7fELF"
    except OSError:
        return False


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    try:
        with path.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
    except OSError as exc:
        fail(f"cannot hash {path}: {exc}")
    return digest.hexdigest()



def verify_final_payload(root: Path, entries: dict[str, dict], replacement_root: Path, excluded_prefixes: list[str]) -> None:
    """Verify the final packaged server tree after all removals and replacements."""
    actual = inventory(root)
    expected = set(entries)
    excluded_expected = {
        path for path in expected
        if any(path.startswith(prefix) for prefix in excluded_prefixes)
    }
    unknown = sorted(set(actual) - expected)
    if unknown:
        fail("unclassified ELF artifacts remain in final server payload: " + ", ".join(unknown))

    payload_real = replacement_root.resolve(strict=True)
    for link in root.rglob("*"):
        if not link.is_symlink():
            continue
        try:
            resolved_link = link.resolve(strict=True)
            resolved_link.relative_to(payload_real)
        except (OSError, ValueError):
            fail(f"final server symlink is broken or escapes payload root: {link.relative_to(root).as_posix()}")
        if is_elf(resolved_link):
            link_rel = link.relative_to(root).as_posix()
            if link_rel != "node":
                try:
                    target_rel = resolved_link.relative_to(root.resolve(strict=True)).as_posix()
                except ValueError:
                    fail(f"unexpected server symlink to an ELF outside the server tree: {link_rel}")
                if target_rel not in expected:
                    fail(f"server symlink aliases an unclassified ELF: {link_rel} -> {target_rel}")

    for rel, item in entries.items():
        target = root / rel
        disposition = item["disposition"]

        if disposition == "remove":
            if target.exists() or target.is_symlink():
                fail(f"removed artifact remains in final server payload: {rel}")
            continue
        if rel in excluded_expected and not target.exists() and not target.is_symlink():
            continue

        if disposition == "replace":
            replacement_rel = Path(item["replacement"]["path"])
            replacement_path = replacement_root / replacement_rel
            try:
                replacement_path.resolve(strict=True).relative_to(replacement_root.resolve(strict=True))
            except (OSError, ValueError):
                fail(f"final replacement is missing or escapes payload root: {replacement_rel}")
            if not replacement_path.is_file() or elf_arch(replacement_path) != item["arch"]:
                fail(f"final replacement is not an ELF of the declared architecture: {replacement_rel}")
            if sha256(replacement_path) == item["replacement"]["upstream_sha256"]:
                fail(f"final replacement is byte-identical to upstream artifact: {rel}")

        if rel == "node" and disposition == "replace":
            if not target.is_symlink() or os.readlink(target) != "../runtime/bin/node":
                fail("final server/node must be the reviewed ../runtime/bin/node symlink")
            if target.resolve(strict=True) != replacement_path.resolve(strict=True):
                fail("final server/node symlink does not resolve to the declared bundled Node")
            continue

        if target.is_symlink() or not target.is_file() or rel not in actual:
            fail(f"required {disposition} ELF artifact is missing or not a regular file: {rel}")
        actual_arch = elf_arch(target)
        if actual_arch != item["arch"]:
            fail(f"final artifact architecture mismatch for {rel}: policy={item['arch']} actual={actual_arch}")
        if disposition == "replace" and replacement_path.resolve(strict=True) != target.resolve(strict=True):
            fail(f"declared replacement path does not match final server artifact: {rel}")

    print(f"PASS: final server payload contains exactly {len(actual)} classified ELF files")
    print("PASS: all remove dispositions are absent and keep/replace dispositions are present")


def run(root: Path, policy_path: Path, apply: bool, bootstrap: bool, verify_replacements: bool, verify_final: bool, replacement_root: Path, exclusions_manifest: Path | None) -> None:
    if not root.is_dir():
        fail(f"server root does not exist: {root}")
    data, entries = load_policy(policy_path)
    excluded_prefixes: list[str] = []
    if exclusions_manifest is not None:
        exclusion_data = load_exclusions_manifest(exclusions_manifest)
        excluded_prefixes = verify_exclusions(root, exclusion_data)
    blockers = [p for p, item in entries.items() if item["disposition"] in {"unresolved", "conditional"}]

    selected_modes = sum((apply, verify_replacements, verify_final))
    if selected_modes > 1:
        fail("--apply, --verify-replacements and --verify-final are mutually exclusive")
    if bootstrap and not (apply or verify_replacements):
        fail("--bootstrap is valid only with --apply or --verify-replacements")
    if verify_final:
        if blockers:
            fail("final payload verification blocked by: " + ", ".join(blockers))
        verify_final_payload(root, entries, replacement_root, excluded_prefixes)
        return
    if verify_replacements:
        if blockers or (data.get("release_ready") is not True and not bootstrap):
            fail("release blocked by: " + ", ".join(blockers + ([] if data.get("release_ready") is True or bootstrap else ["manifest release_ready is not true"])))
        for rel, item in entries.items():
            if item["disposition"] != "replace":
                continue
            replacement = item["replacement"]
            replacement_rel = Path(replacement["path"])
            target = replacement_root / replacement_rel
            try:
                target.resolve(strict=True).relative_to(replacement_root.resolve(strict=True))
            except (OSError, ValueError):
                fail(f"replacement path is missing or escapes payload root: {replacement_rel}")
            if not target.is_file():
                fail(f"Bionic replacement missing: {replacement_rel}")
            actual_arch = elf_arch(target)
            if actual_arch != item["arch"]:
                fail(f"replacement architecture mismatch for {rel}: policy={item['arch']} actual={actual_arch}")
            actual_sha256 = sha256(target)
            if actual_sha256 == replacement["upstream_sha256"]:
                fail(f"replacement is byte-identical to upstream artifact: {rel}")
            print(f"REPLACEMENT_OK {rel} -> {replacement_rel} sha256={actual_sha256}")
        print("PASS: all declared replacement artifacts exist as target-architecture ELF files")
        return

    actual = inventory(root)
    expected = set(entries)
    excluded_expected = {
        path for path in expected
        if any(path.startswith(prefix) for prefix in excluded_prefixes)
    }
    missing = sorted(expected - set(actual) - excluded_expected)
    unknown = sorted(set(actual) - expected)
    if missing:
        fail("policy paths missing from upstream payload: " + ", ".join(missing))
    if unknown:
        fail("unclassified upstream ELF artifacts: " + ", ".join(unknown))

    for rel, item in entries.items():
        if rel in excluded_expected and rel not in actual:
            continue
        actual_arch = elf_arch(actual[rel])
        if actual_arch != item["arch"]:
            fail(f"architecture mismatch for {rel}: policy={item['arch']} actual={actual_arch}")

    if blockers:
        print(f"PASS: {len(entries)} upstream ELF artifacts inventoried")
        print(f"PASS: {len(actual)} ELF files matched exactly; no unknown artifacts")
        fail("release blocked by: " + ", ".join(blockers))
    if data.get("release_ready") is not True and not bootstrap:
        fail("release blocked: manifest release_ready is not true (use --apply --bootstrap only for a non-release build)")

    if apply:
        for rel, item in entries.items():
            if item["disposition"] == "remove" and rel in actual:
                target = actual[rel]
                target.unlink()
                print(f"POLICY_REMOVED {rel}")
    mode = "applied (bootstrap; release gate remains closed)" if apply and bootstrap else ("applied" if apply else "validated")
    print(f"PASS: native artifact policy {mode} ({len(entries)} entries)")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("server_root", type=Path)
    parser.add_argument("--policy", type=Path, default=DEFAULT_POLICY)
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--bootstrap", action="store_true", help="allow a non-release payload only when every ELF disposition is resolved")
    parser.add_argument("--verify-replacements", action="store_true")
    parser.add_argument("--verify-final", action="store_true", help="verify the final server ELF inventory after removals and replacements")
    parser.add_argument("--replacement-root", type=Path, help="payload root for structured replacement paths")
    parser.add_argument("--exclusions-manifest", type=Path, help="reviewed manifest for extensions already excluded from the payload")
    args = parser.parse_args()
    selected_modes = sum((args.apply, args.verify_replacements, args.verify_final))
    if selected_modes > 1:
        parser.error("--apply, --verify-replacements and --verify-final are mutually exclusive")
    if args.bootstrap and args.verify_final:
        parser.error("--bootstrap cannot be used with --verify-final")
    replacement_root = (args.replacement_root or args.server_root).resolve()
    run(args.server_root.resolve(), args.policy.resolve(), args.apply, args.bootstrap, args.verify_replacements, args.verify_final, replacement_root, args.exclusions_manifest.resolve() if args.exclusions_manifest else None)


if __name__ == "__main__":
    main()
