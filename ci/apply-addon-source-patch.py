#!/usr/bin/env python3
"""Apply a manifest-pinned exact-byte patch to a fetched native addon source.

The pinned Termux node headers ship `config.gypi` with the gyp variable
`OS: "android"`, and node-gyp copies those variables into the generated build
configuration. Upstream addon build files that only select their Unix
implementation for `OS=="mac" or OS=="linux"` therefore compile without their
platform sources on Android. The pinned kerberos addon loses
`src/unix/kerberos_unix.cc` in that case, the `KerberosClient::Step` and
`KerberosServer::Step` methods stay undefined, and the addon fails to load
with a missing C++ symbol.

This tool applies the exact-byte replacement that
`runtime/manifest/addons.json` declares for the addon. It refuses to write a
file whose content does not match the pinned source SHA-256, it requires the
exact number of replacement occurrences, and it refuses to write a result whose
content does not match the pinned result SHA-256.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
import tempfile
from pathlib import Path, PurePosixPath
from typing import Any

HEX_SHA256 = 64


class PatchError(Exception):
    """An input or patch contract violation."""


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def require_string(value: Any, label: str) -> str:
    if not isinstance(value, str) or not value:
        raise PatchError(f"{label} must be a non-empty string")
    return value


def require_hash(value: Any, label: str) -> str:
    text = require_string(value, label)
    if len(text) != HEX_SHA256 or any(c not in "0123456789abcdef" for c in text):
        raise PatchError(f"{label} must be a lowercase SHA-256 hex digest")
    return text


def safe_relative_path(value: str, label: str) -> Path:
    pure = PurePosixPath(value)
    if pure.is_absolute() or not pure.parts or any(part in ("", ".", "..") for part in pure.parts):
        raise PatchError(f"{label} is not a safe relative path: {value!r}")
    if "\\" in value or "\x00" in value:
        raise PatchError(f"{label} contains an invalid path character")
    return Path(*pure.parts)


def read_json(path: Path, label: str) -> dict[str, Any]:
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise PatchError(f"cannot read {label}: {exc}") from exc
    if not isinstance(value, dict):
        raise PatchError(f"{label} must contain a JSON object")
    return value


def find_addon(document: dict[str, Any], name: str) -> dict[str, Any]:
    addons = document.get("addons")
    if not isinstance(addons, list):
        raise PatchError("addon manifest must contain an 'addons' array")
    for entry in addons:
        if isinstance(entry, dict) and entry.get("name") == name:
            return entry
    raise PatchError(f"the addon manifest does not declare the addon {name!r}")


def apply_patch(source_dir: Path, patch: dict[str, Any], dry_run: bool) -> str:
    label = "source_patch"
    patch_id = require_string(patch.get("id"), f"{label}.id")
    operation = require_string(patch.get("operation"), f"{label}.operation")
    if operation != "exact_byte_replacement":
        raise PatchError(f"{label}.operation {operation!r} is not supported")
    target_file = require_string(patch.get("target_file"), f"{label}.target_file")
    relative = safe_relative_path(target_file, f"{label}.target_file")
    expected_source = require_hash(patch.get("expected_source_sha256"), f"{label}.expected_source_sha256")
    expected_result = require_hash(patch.get("expected_result_sha256"), f"{label}.expected_result_sha256")
    occurrences = patch.get("expected_occurrences")
    if not isinstance(occurrences, int) or isinstance(occurrences, bool) or occurrences < 1:
        raise PatchError(f"{label}.expected_occurrences must be a positive integer")
    find = require_string(patch.get("find"), f"{label}.find").encode("utf-8")
    replace = require_string(patch.get("replace"), f"{label}.replace").encode("utf-8")

    target = source_dir / relative
    try:
        original = target.read_bytes()
    except OSError as exc:
        raise PatchError(f"cannot read the patched addon source file {target}: {exc}") from exc
    if sha256(original) != expected_source:
        raise PatchError(
            f"{target_file} does not match the pinned upstream source hash: "
            f"expected {expected_source}, got {sha256(original)}"
        )
    found = original.count(find)
    if found != occurrences:
        raise PatchError(
            f"{target_file} contains {found} occurrences of the patched expression, "
            f"expected {occurrences}"
        )
    patched = original.replace(find, replace)
    result = sha256(patched)
    if result != expected_result:
        raise PatchError(
            f"the patched {target_file} does not match the pinned result hash: "
            f"expected {expected_result}, got {result}"
        )
    if not dry_run:
        handle, temporary = tempfile.mkstemp(dir=str(target.parent), prefix=".addon-source-patch-")
        try:
            with os.fdopen(handle, "wb") as stream:
                stream.write(patched)
            os.replace(temporary, target)
        except BaseException:
            if os.path.exists(temporary):
                os.unlink(temporary)
            raise
    return patch_id


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", required=True, type=Path)
    parser.add_argument("--addon", required=True)
    parser.add_argument("--source-dir", required=True, type=Path)
    parser.add_argument("--dry-run", action="store_true")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        document = read_json(args.manifest, "addon manifest")
        addon = find_addon(document, args.addon)
        patch = addon.get("source_patch")
        if patch is None:
            print(f"ADDON_SOURCE_PATCH_NONE {args.addon}")
            return 0
        if not isinstance(patch, dict):
            raise PatchError("the declared source_patch must be an object")
        patch_id = apply_patch(args.source_dir, patch, args.dry_run)
    except PatchError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    print(f"ADDON_SOURCE_PATCH {args.addon} {patch_id}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
