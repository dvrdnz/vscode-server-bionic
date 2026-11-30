#!/usr/bin/env python3
"""Structural and fail-closed checks for the native artifact policy."""

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
POLICY = ROOT / "runtime/manifest/native-artifacts.json"

ALLOWED_DISPOSITIONS = {"keep", "replace", "remove", "conditional", "unresolved"}
REQUIRED_FIELDS = {"path", "format", "arch", "abi", "disposition", "consumer", "evidence"}
BLOCKING_DISPOSITIONS = {"conditional", "unresolved"}


def fail(message: str) -> None:
    print(f"FAIL: {message}", file=sys.stderr)
    raise SystemExit(1)


def main() -> None:
    try:
        data = json.loads(POLICY.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        fail(f"cannot read policy: {exc}")

    if data.get("schema_version") != 1:
        fail("unsupported or missing schema_version")
    upstream = data.get("upstream")
    if not isinstance(upstream, dict):
        fail("upstream must be an object")
    if upstream.get("version") != "1.148.0":
        fail("unexpected upstream version")
    if upstream.get("commit") != "661626d0e72f97806550790a98fb87116c9db825":
        fail("unexpected upstream commit")

    gate = data.get("release_gate")
    if not isinstance(gate, dict):
        fail("release_gate must be an object")
    if gate.get("unknown_artifacts_block") is not True:
        fail("unknown_artifacts_block must be true")
    blocking = gate.get("blocking_dispositions")
    if not isinstance(blocking, list) or not BLOCKING_DISPOSITIONS.issubset(set(blocking)):
        fail("release gate must block both conditional and unresolved artifacts")

    artifacts = data.get("artifacts")
    if not isinstance(artifacts, list) or not artifacts:
        fail("artifacts must be a non-empty list")
    seen = set()
    blockers = []
    errors = []
    for index, artifact in enumerate(artifacts):
        if not isinstance(artifact, dict):
            errors.append(f"artifact[{index}] must be an object")
            continue
        missing = REQUIRED_FIELDS - artifact.keys()
        if missing:
            errors.append(f"artifact[{index}] missing fields: {', '.join(sorted(missing))}")
            continue
        path = artifact["path"]
        if not isinstance(path, str) or not path:
            errors.append(f"artifact[{index}] has invalid path")
            continue
        candidate = Path(path)
        if candidate.is_absolute() or ".." in candidate.parts:
            errors.append(f"unsafe artifact path: {path}")
        if path in seen:
            errors.append(f"duplicate artifact path: {path}")
        seen.add(path)
        disposition = artifact["disposition"]
        if disposition not in ALLOWED_DISPOSITIONS:
            errors.append(f"{path}: invalid disposition {disposition!r}")
        for field in ("format", "arch", "abi", "consumer", "evidence"):
            if not isinstance(artifact[field], str) or not artifact[field].strip():
                errors.append(f"{path}: {field} must be a non-empty string")
        if disposition == "replace":
            replacement = artifact.get("replacement")
            if not isinstance(replacement, dict):
                errors.append(f"{path}: replace requires a structured replacement object")
            else:
                replacement_path = replacement.get("path")
                upstream_sha256 = replacement.get("upstream_sha256")
                if not isinstance(replacement_path, str) or not replacement_path.strip():
                    errors.append(f"{path}: replacement.path is required")
                elif Path(replacement_path).is_absolute() or ".." in Path(replacement_path).parts:
                    errors.append(f"{path}: unsafe replacement.path")
                if not isinstance(upstream_sha256, str) or len(upstream_sha256) != 64 or any(c not in "0123456789abcdef" for c in upstream_sha256):
                    errors.append(f"{path}: replacement.upstream_sha256 must be lowercase SHA-256")
        if disposition in BLOCKING_DISPOSITIONS:
            blockers.append(path)

    if errors:
        for error in errors:
            print(f"ERROR: {error}", file=sys.stderr)
        raise SystemExit(1)
    if blockers and data.get("release_ready") is not False:
        fail("release_ready must be false while conditional/unresolved artifacts exist")
    if blockers:
        print(f"PASS: {len(artifacts)} artifact entries validated")
        print(f"PASS: {len(seen)} unique paths")
        print(f"PASS: {len(blockers)} blocking artifacts keep release blocked")
    else:
        if data.get("release_ready") is not True:
            fail("release_ready must be true when no blocking artifacts remain")
        print(f"PASS: {len(artifacts)} artifact entries validated")
        print(f"PASS: {len(seen)} unique paths")
        print("PASS: no conditional or unresolved artifacts")
    print("PASS: unknown artifacts are configured to block release")


if __name__ == "__main__":
    main()
