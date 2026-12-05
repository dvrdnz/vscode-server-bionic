#!/usr/bin/env python3
"""Convert legacy replacement descriptions to verifiable path/hash records."""
from __future__ import annotations

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
POLICY = ROOT / "runtime/manifest/native-artifacts.json"

UPSTREAM_SHA256 = {
    "node": "c8c5721679d8d1a09e9987e345d5f9a64899bb85f7a384783ba8a93e6e62348a",
    "node_modules/vsda/build/Release/vsda.node": "3d96eb6f90b6ef9c954620daf74015e62f621ca6fa3cdec4135ac6b09ece5521",
    "node_modules/node-pty/build/Release/pty.node": "bb2775d227f33ff325bc4e4cd68ad5fa883c1967ddd2e84afa9ac5756bee9e7c",
    "node_modules/kerberos/build/Release/kerberos.node": "c9c7b3e5ea999944b13c2c2d5d7f0854fb6c7b31c8ce15dff21fe0bf06477368",
    "node_modules/@parcel/watcher/build/Release/watcher.node": "ad3e0571aedae4c3e29e3d384e3d0d26e23584ddce1881c0656317a9aa81fbdc",
    "node_modules/@vscode/native-watchdog/build/Release/watchdog.node": "d12bd7b784fe7f1eb2097dc48269196d3b840483932c1ca5820769b8dc49e04e",
    "node_modules/@vscode/sqlite3/build/Release/vscode-sqlite3.node": "5e9c1c6cbe7d4a4b0405e98a97dcc879a92c7cd3907ed9b72819c20f0733d54b",
    "node_modules/@vscode/spdlog/build/Release/spdlog.node": "12bfaec318108ade74b7b3e36c4fecaf47b055fe7c40a03f667c7aa3f6662013",
}


def main() -> None:
    try:
        data = json.loads(POLICY.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise SystemExit(f"ERROR: cannot read native artifact policy: {exc}")

    entries = {item.get("path"): item for item in data.get("artifacts", [])}
    if len(entries) != len(data.get("artifacts", [])):
        raise SystemExit("ERROR: duplicate or invalid artifact paths")
    if set(UPSTREAM_SHA256) != {path for path, item in entries.items() if item.get("disposition") == "replace"}:
        raise SystemExit("ERROR: replace entries differ from the pinned upstream hash inventory")

    for path, digest in UPSTREAM_SHA256.items():
        item = entries[path]
        expected_replacement_path = "runtime/bin/node" if path == "node" else "shared-addons/" + path
        existing = item.get("replacement")
        replacement = {"path": expected_replacement_path, "upstream_sha256": digest}
        if isinstance(existing, dict) and existing != replacement:
            raise SystemExit(f"ERROR: conflicting replacement metadata for {path}")
        item["replacement"] = replacement

    POLICY.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
    print(f"PASS: migrated {len(UPSTREAM_SHA256)} replacement entries to path + upstream SHA-256")


if __name__ == "__main__":
    main()
