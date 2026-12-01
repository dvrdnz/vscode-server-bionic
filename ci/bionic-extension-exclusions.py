#!/usr/bin/env python3
"""Apply or verify reviewed Bionic extension exclusions."""
from __future__ import annotations

import argparse
from pathlib import Path

from bionic_extension_exclusions import apply_exclusions, load_manifest, verify_exclusions


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("server_root", type=Path)
    parser.add_argument("--manifest", type=Path, required=True)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--apply", action="store_true")
    mode.add_argument("--verify", action="store_true")
    args = parser.parse_args()
    data = load_manifest(args.manifest)
    root = args.server_root.resolve()
    if args.apply:
        apply_exclusions(root, data)
    else:
        verify_exclusions(root, data)
    print("PASS: Bionic extension exclusion " + ("applied" if args.apply else "verified"))


if __name__ == "__main__":
    main()
