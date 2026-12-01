#!/usr/bin/env python3
"""Locate legacy ICU-60 symbol references in a staged Bionic payload.

This is diagnostic, not a compatibility waiver. The historical
`bionic-icu: couldn't find u_hasBinaryProperty_60` warning remains a release
blocker until its source and runtime effect are proven on-device.
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
from pathlib import Path

LEGACY = re.compile(rb"\b(u_[A-Za-z0-9_]+_60)\b")
WARNING = b"bionic-icu"
ELF_MAGIC = b"\x7fELF"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("payload", type=Path)
    parser.add_argument("--require-no-icu60", action="store_true")
    args = parser.parse_args()
    root = args.payload.resolve()
    if not root.is_dir():
        print(f"ERROR: payload root is not a directory: {root}", file=sys.stderr)
        return 2

    findings: list[tuple[str, str]] = []
    scanned = 0
    for path in sorted(root.rglob("*")):
        if not path.is_file() or path.is_symlink():
            continue
        try:
            data = path.read_bytes()
        except OSError as exc:
            print(f"ERROR: cannot scan {path}: {exc}", file=sys.stderr)
            return 2
        scanned += 1
        rel = path.relative_to(root).as_posix()
        for match in sorted(set(LEGACY.findall(data))):
            findings.append((rel, match.decode("ascii", errors="replace")))
        if WARNING in data:
            findings.append((rel, "bionic-icu diagnostic string"))

        if data.startswith(ELF_MAGIC):
            result = subprocess.run(
                ["readelf", "--dyn-syms", "--wide", str(path)],
                check=False,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            if result.returncode == 0:
                for symbol in sorted(set(LEGACY.findall(result.stdout.encode()))):
                    findings.append((rel, f"dynamic-symbol:{symbol.decode('ascii')}"))

    unique = sorted(set(findings))
    if unique:
        for path, symbol in unique:
            print(f"ICU_LEGACY_REFERENCE path={path} symbol={symbol}")
    else:
        print("ICU_LEGACY_REFERENCE_NONE: no ICU-60 symbol or bionic-icu diagnostic string found in staged payload")
    print(f"ICU_SCAN_FILES={scanned}")
    print("ICU_WARNING_STATUS=UNRESOLVED: absence of a bundled reference does not prove the device warning is fixed")
    if args.require_no_icu60 and unique:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
