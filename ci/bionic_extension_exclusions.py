"""Strict manifest handling for extensions excluded from the Bionic payload."""
from __future__ import annotations

import json
import shutil
from pathlib import Path

EXPECTED_UPSTREAM_VERSION = "1.148.0"
EXPECTED_UPSTREAM_COMMIT = "661626d0e72f97806550790a98fb87116c9db825"
EXPECTED_EXCLUSION = {
    "extension_id": "GitHub.copilot-chat",
    "publisher": "GitHub",
    "name": "copilot-chat",
    "path": "extensions/copilot",
    "action": "remove",
}


def fail(message: str) -> None:
    raise SystemExit(f"ERROR: Bionic extension exclusions: {message}")


def load_manifest(path: Path) -> dict:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        fail(f"cannot read {path}: {exc}")
    if not isinstance(data, dict) or set(data) != {"schema_version", "profile", "upstream", "exclusions"}:
        fail("manifest has missing or unexpected top-level fields")
    if data["schema_version"] != 1 or data["profile"] != "termux-bionic-aarch64":
        fail("unsupported schema_version or profile")
    upstream = data["upstream"]
    if upstream != {"version": EXPECTED_UPSTREAM_VERSION, "commit": EXPECTED_UPSTREAM_COMMIT}:
        fail("upstream version/commit does not match the pinned VS Code Server")
    exclusions = data["exclusions"]
    if not isinstance(exclusions, list) or len(exclusions) != 1:
        fail("exactly one reviewed extension exclusion is required")
    item = exclusions[0]
    if not isinstance(item, dict) or set(item) != set(EXPECTED_EXCLUSION) | {"reason"}:
        fail("exclusion has missing or unexpected fields")
    for key, expected in EXPECTED_EXCLUSION.items():
        if item.get(key) != expected:
            fail(f"unexpected {key}: {item.get(key)!r}")
    if not isinstance(item.get("reason"), str) or len(item["reason"].strip()) < 20:
        fail("exclusion reason must be a substantive non-empty explanation")
    rel = Path(item["path"])
    if rel.is_absolute() or ".." in rel.parts or rel.as_posix() != item["path"]:
        fail("unsafe extension path")
    return data


def target_for(server_root: Path, item: dict) -> Path:
    root = server_root.resolve(strict=True)
    target = root / item["path"]
    current = root
    for part in Path(item["path"]).parts:
        current = current / part
        if current.is_symlink():
            fail(f"extension path contains a symlink: {current.relative_to(root)}")
    try:
        target.resolve(strict=False).relative_to(root)
    except ValueError:
        fail("extension path escapes server root")
    return target


def verify_identity(target: Path, item: dict) -> None:
    if target.is_symlink() or not target.is_dir():
        fail(f"expected a real extension directory: {item['path']}")
    package = target / "package.json"
    if package.is_symlink() or not package.is_file():
        fail("extension package.json is missing or is a symlink")
    try:
        metadata = json.loads(package.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        fail(f"cannot read extension package.json: {exc}")
    actual_id = f"{metadata.get('publisher')}.{metadata.get('name')}"
    if actual_id != item["extension_id"] or metadata.get("publisher") != item["publisher"] or metadata.get("name") != item["name"]:
        fail(f"extension identity mismatch: expected {item['extension_id']}, got {actual_id}")
    if not isinstance(metadata.get("version"), str) or not metadata["version"].strip():
        fail("extension version is missing")


def apply_exclusions(server_root: Path, data: dict) -> None:
    if not server_root.is_dir():
        fail(f"server root does not exist: {server_root}")
    for item in data["exclusions"]:
        target = target_for(server_root, item)
        verify_identity(target, item)
        shutil.rmtree(target)
        if target.exists() or target.is_symlink():
            fail(f"excluded extension remains after removal: {item['path']}")
        print(f"EXTENSION_EXCLUDED {item['extension_id']} path={item['path']}")


def verify_exclusions(server_root: Path, data: dict) -> list[str]:
    if not server_root.is_dir():
        fail(f"server root does not exist: {server_root}")
    prefixes = []
    for item in data["exclusions"]:
        target = target_for(server_root, item)
        if target.exists() or target.is_symlink():
            fail(f"excluded extension is still present: {item['path']}")
        prefixes.append(item["path"].rstrip("/") + "/")
        print(f"EXTENSION_EXCLUSION_VERIFIED {item['extension_id']} path={item['path']}")
    return prefixes
