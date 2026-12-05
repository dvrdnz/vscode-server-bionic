#!/usr/bin/env python3
"""Verify every built native addon against the hash pinned in the manifest.

The manifest pin is only useful if the build compares it with the artifact it
produced. Without that comparison a pinned hash is decorative: the build would
report a matching hash while shipping different bytes.

The bootstrap hash mode learns the hashes of the first build and may therefore
report a pending hash. Candidate and release modes require every addon to be
pinned and every built addon to match its pin exactly; candidate mode does not
open the separate native-artifact release gate.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path
from typing import Any

HEX_SHA256 = 64


def fail(message: str) -> None:
    print(f"ERROR: {message}", file=sys.stderr)
    raise SystemExit(1)


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def safe_relative_path(value: Any, label: str) -> Path:
    if not isinstance(value, str) or not value:
        fail(f"{label} must be a non-empty relative path")
    path = Path(value)
    if path.is_absolute() or ".." in path.parts:
        fail(f"{label} is not a safe relative path: {value!r}")
    return path


def verify(manifest_path: Path, server_root: Path, mode: str) -> None:
    try:
        document = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        fail(f"cannot read the addon manifest: {exc}")
    addons = document.get("addons")
    if not isinstance(addons, list) or not addons:
        fail("the addon manifest does not declare any addon")

    pending: list[str] = []
    mismatched: list[str] = []
    for index, addon in enumerate(addons):
        label = f"addons[{index}]"
        if not isinstance(addon, dict):
            fail(f"{label} must be an object")
        name = addon.get("name")
        if not isinstance(name, str) or not name:
            fail(f"{label}.name must be a non-empty string")
        artifact = safe_relative_path(addon.get("artifact"), f"{label}.artifact")
        pinned = addon.get("sha256")
        if pinned is not None and (
            not isinstance(pinned, str)
            or len(pinned) != HEX_SHA256
            or any(c not in "0123456789abcdef" for c in pinned)
        ):
            fail(f"{label}.sha256 must be a lowercase SHA-256 hex digest")
        path = server_root / artifact
        if not path.is_file():
            fail(f"missing built addon: {name}")
        actual = sha256(path)
        if pinned is None:
            pending.append(name)
            print(f"ADDON_HASH_PENDING {name} {actual}")
            continue
        if pinned != actual:
            mismatched.append(name)
            print(f"ADDON_HASH_MISMATCH {name} expected={pinned} actual={actual}")
            continue
        print(f"ADDON_HASH_VERIFIED {name} {actual}")

    if mismatched:
        fail(
            "the built native addons differ from the pinned manifest hashes: "
            + ", ".join(mismatched)
        )
    if pending:
        if mode != "bootstrap":
            fail(
                f"the {mode} build requires every native addon hash to be pinned, pending: "
                + ", ".join(pending)
            )
        print(f"ADDON_HASH_LEARNED {len(pending)} pending hashes in bootstrap mode")
    else:
        print(f"ADDON_HASHES_VERIFIED {len(addons)}")


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", required=True, type=Path)
    parser.add_argument("--server-root", required=True, type=Path)
    parser.add_argument("--mode", required=True, choices=("bootstrap", "candidate", "release"))
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        verify(args.manifest, args.server_root, args.mode)
    except SystemExit:
        raise
    except OSError as exc:
        fail(f"cannot read a built native addon: {exc}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
