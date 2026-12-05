"""Strict manifest handling for extensions excluded from the Bionic payload."""
from __future__ import annotations

import hashlib
import json
import shutil
from pathlib import Path

EXPECTED_EXCLUSION = {
    "extension_id": "GitHub.copilot-chat",
    "publisher": "GitHub",
    "name": "copilot-chat",
    "path": "extensions/copilot",
    "action": "remove",
}


def fail(message: str) -> None:
    raise SystemExit(f"ERROR: Bionic extension exclusions: {message}")


def load_manifest(path: Path, expected_release: dict) -> dict:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        fail(f"cannot read {path}: {exc}")
    if not isinstance(data, dict) or set(data) != {"schema_version", "profile", "upstream", "exclusions"}:
        fail("manifest has missing or unexpected top-level fields")
    if data["schema_version"] != 1 or data["profile"] != "termux-bionic-aarch64":
        fail("unsupported schema_version or profile")
    expected_identity = {
        "version": expected_release.get("version"),
        "commit": expected_release.get("commit"),
    }
    upstream = data["upstream"]
    if upstream != expected_identity:
        fail(
            "upstream version/commit does not match selected server release "
            f"{expected_identity['version']} ({expected_identity['commit']})"
        )
    exclusions = data["exclusions"]
    if not isinstance(exclusions, list) or len(exclusions) != 1:
        fail("exactly one reviewed extension exclusion is required")
    item = exclusions[0]
    allowed_fields = set(EXPECTED_EXCLUSION) | {"reason", "version", "package_json_sha256"}
    if not isinstance(item, dict) or not (set(EXPECTED_EXCLUSION) | {"reason"}).issubset(item) or set(item) - allowed_fields:
        fail("exclusion has missing or unexpected fields")
    for key, expected in EXPECTED_EXCLUSION.items():
        if item.get(key) != expected:
            fail(f"unexpected {key}: {item.get(key)!r}")
    if not isinstance(item.get("reason"), str) or len(item["reason"].strip()) < 20:
        fail("exclusion reason must be a substantive non-empty explanation")
    if ("version" in item) != ("package_json_sha256" in item):
        fail("version and package_json_sha256 must be pinned together")
    if "version" in item:
        if not isinstance(item["version"], str) or not item["version"].strip():
            fail("pinned extension version must be a non-empty string")
        digest = item["package_json_sha256"]
        if not isinstance(digest, str) or len(digest) != 64 or any(c not in "0123456789abcdef" for c in digest):
            fail("package_json_sha256 must be lowercase SHA-256")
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
    if "version" in item and metadata["version"] != item["version"]:
        fail(f"extension version mismatch: expected {item['version']}, got {metadata['version']}")
    if "package_json_sha256" in item:
        actual_digest = hashlib.sha256(package.read_bytes()).hexdigest()
        if actual_digest != item["package_json_sha256"]:
            fail(
                "extension package.json digest mismatch: "
                f"expected {item['package_json_sha256']}, got {actual_digest}"
            )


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
