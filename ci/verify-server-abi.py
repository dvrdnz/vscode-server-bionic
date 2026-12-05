#!/usr/bin/env python3
"""Verify a VS Code Server tree targets the shared Node runtime ABI."""
from __future__ import annotations

import argparse
import json
from pathlib import Path


def fail(message: str) -> None:
    raise SystemExit(f"ERROR: server native ABI: {message}")


def verify(server_root: Path, version: str, commit: str, node_target: str) -> None:
    if not server_root.is_dir():
        fail(f"server root does not exist: {server_root}")
    try:
        product = json.loads((server_root / "product.json").read_text(encoding="utf-8"))
        package = json.loads((server_root / "package.json").read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        fail(f"cannot read server identity metadata: {exc}")

    if product.get("version") != version or product.get("commit") != commit:
        fail(
            f"server identity mismatch: expected {version}/{commit}, "
            f"got {product.get('version')!r}/{product.get('commit')!r}"
        )

    native_build = package.get("nativeBuild")
    if not isinstance(native_build, dict):
        fail("package.json nativeBuild metadata is missing or invalid")
    runtime = native_build.get("runtime")
    target = native_build.get("target")
    if runtime != "node" or target != node_target:
        fail(
            f"server nativeBuild requires {runtime!r}/{target!r}; "
            f"shared runtime is node/{node_target}"
        )
    print(f"SERVER_NATIVE_ABI_VERIFIED version={version} commit={commit} node={node_target}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--server-root", required=True, type=Path)
    parser.add_argument("--version", required=True)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--node-target", required=True)
    args = parser.parse_args()
    verify(args.server_root, args.version, args.commit, args.node_target)


if __name__ == "__main__":
    main()
