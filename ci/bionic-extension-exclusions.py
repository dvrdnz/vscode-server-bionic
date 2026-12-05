#!/usr/bin/env python3
"""Apply or verify reviewed Bionic extension exclusions."""
from __future__ import annotations

import argparse
from pathlib import Path

from bionic_extension_exclusions import apply_exclusions, load_manifest, verify_exclusions
from server_release_catalog import DEFAULT_RELEASE_CATALOG, load_selected_release


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("server_root", type=Path)
    parser.add_argument("--manifest", type=Path, help="exclusion manifest; defaults to the selected release manifest")
    parser.add_argument("--release-version", help="catalog version to validate (defaults to catalog default_release)")
    parser.add_argument("--release-catalog", type=Path, default=DEFAULT_RELEASE_CATALOG)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--apply", action="store_true")
    mode.add_argument("--verify", action="store_true")
    args = parser.parse_args()
    selected_release = load_selected_release(args.release_version, args.release_catalog.resolve())
    manifest_path = args.manifest or (Path(__file__).resolve().parents[1] / selected_release["manifests"]["extension_exclusions"])
    data = load_manifest(manifest_path.resolve(), selected_release)
    root = args.server_root.resolve()
    if args.apply:
        apply_exclusions(root, data)
    else:
        verify_exclusions(root, data)
    print("PASS: Bionic extension exclusion " + ("applied" if args.apply else "verified"))


if __name__ == "__main__":
    main()
