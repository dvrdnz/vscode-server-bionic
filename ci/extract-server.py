#!/usr/bin/env python3
"""Safely extract a downloaded VS Code Server tarball."""
from __future__ import annotations
import pathlib, sys, tarfile
archive = pathlib.Path(sys.argv[1])
destination = pathlib.Path(sys.argv[2])
destination.mkdir(parents=True, exist_ok=True)
with tarfile.open(archive, "r:gz") as tf:
    # Python's data filter rejects absolute paths, traversal, and unsafe links.
    tf.extractall(destination, filter="data")
print(f"SERVER_TAR_EXTRACTED {archive.stat().st_size} bytes")
