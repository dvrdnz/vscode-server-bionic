"""Select a pinned, complete VS Code Server release from the project catalog."""
from __future__ import annotations

import json
import re
from pathlib import Path, PurePosixPath
import argparse
import sys

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_RELEASE_CATALOG = ROOT / "runtime/manifest/server-releases.json"
PROFILE = "termux-bionic-aarch64"
MANIFEST_KEYS = {"patches", "native_artifacts", "extension_exclusions"}
COMMIT_RE = re.compile(r"^[0-9a-f]{40}$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")


def fail(message: str) -> None:
    raise SystemExit(f"ERROR: server release catalog: {message}")


def load_selected_release(
    version: str | None = None,
    catalog_path: Path = DEFAULT_RELEASE_CATALOG,
) -> dict:
    """Return one catalog release, refusing unknown or not-yet-complete entries."""
    try:
        catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        fail(f"cannot read {catalog_path}: {exc}")

    if not isinstance(catalog, dict) or catalog.get("schema_version") != 1:
        fail("unsupported catalog schema_version")
    if catalog.get("profile") != PROFILE:
        fail(f"unsupported profile: {catalog.get('profile')!r}")

    default_version = catalog.get("default_release")
    if not isinstance(default_version, str) or not default_version.strip():
        fail("default_release must be a non-empty version string")

    raw_releases = catalog.get("releases")
    if not isinstance(raw_releases, list) or not raw_releases:
        fail("releases must be a non-empty list")

    releases: dict[str, dict] = {}
    commits: set[str] = set()
    for index, raw in enumerate(raw_releases):
        if not isinstance(raw, dict):
            fail(f"releases[{index}] must be an object")
        release_version = raw.get("version")
        commit = raw.get("commit")
        archive_sha256 = raw.get("archive_sha256")
        archive_sha256_status = raw.get("archive_sha256_status")
        status = raw.get("manifest_status")
        manifests = raw.get("manifests")
        if not isinstance(release_version, str) or not release_version.strip():
            fail(f"releases[{index}].version must be a non-empty string")
        if release_version in releases:
            fail(f"duplicate release version: {release_version}")
        if not isinstance(commit, str) or not COMMIT_RE.fullmatch(commit):
            fail(f"releases[{index}].commit must be a full lowercase Git SHA")
        if commit in commits:
            fail(f"duplicate release commit: {commit}")
        if not isinstance(archive_sha256, str) or not SHA256_RE.fullmatch(archive_sha256):
            fail(f"releases[{index}].archive_sha256 must be a lowercase SHA-256")
        if archive_sha256_status not in {"verified", "declared_unverified"}:
            fail(f"releases[{index}].archive_sha256_status must be verified or declared_unverified")
        if status == "complete" and archive_sha256_status != "verified":
            fail(f"release {release_version} cannot be complete with an unverified archive digest")
        source_evidence = raw.get("source_evidence")
        if source_evidence is not None:
            relative = PurePosixPath(source_evidence) if isinstance(source_evidence, str) else None
            if relative is None or relative.is_absolute() or ".." in relative.parts or relative.as_posix() != source_evidence:
                fail(f"releases[{index}].source_evidence must be a safe relative path")
        if status not in {"complete", "pending"}:
            fail(f"releases[{index}].manifest_status must be complete or pending")
        if not isinstance(manifests, dict) or set(manifests) != MANIFEST_KEYS:
            fail(f"releases[{index}].manifests must declare exactly {sorted(MANIFEST_KEYS)}")
        for key, value in manifests.items():
            if not isinstance(value, str) or not value.strip():
                fail(f"releases[{index}].manifests.{key} must be a non-empty path")
            relative = PurePosixPath(value)
            if relative.is_absolute() or ".." in relative.parts or relative.as_posix() != value:
                fail(f"releases[{index}].manifests.{key} is not a safe relative path")
        releases[release_version] = raw
        commits.add(commit)

    default = releases.get(default_version)
    if default is None:
        fail(f"default_release {default_version!r} is not present in releases")
    if default["manifest_status"] != "complete":
        fail(f"default_release {default_version} does not have complete manifests")

    selected_version = version if version is not None else default_version
    if not isinstance(selected_version, str) or not selected_version.strip():
        fail("selected release version must be a non-empty string")
    selected = releases.get(selected_version)
    if selected is None:
        fail(f"unknown release version: {selected_version}")
    if selected["manifest_status"] != "complete":
        fail(
            f"release {selected_version} is pending; its version-specific manifests "
            "must be completed and validated before use"
        )
    return selected


def load_complete_releases(catalog_path: Path = DEFAULT_RELEASE_CATALOG) -> list[dict]:
    """Return every complete release, preserving catalog order.

    Each entry is reloaded through load_selected_release so the same full
    catalog validation and release-bound manifest checks apply to every row.
    Pending entries are intentionally omitted from a multi-server payload.
    """
    try:
        catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        fail(f"cannot read {catalog_path}: {exc}")
    raw_releases = catalog.get("releases") if isinstance(catalog, dict) else None
    if not isinstance(raw_releases, list):
        fail("releases must be a non-empty list")
    versions = [
        item.get("version")
        for item in raw_releases
        if isinstance(item, dict) and item.get("manifest_status") == "complete"
    ]
    if not versions:
        fail("catalog contains no complete server releases")
    return [load_selected_release(version, catalog_path) for version in versions]


def _release_fields(selected: dict) -> tuple[str, ...]:
    fields = (
        selected["version"],
        selected["commit"],
        selected["archive_sha256"],
        selected["archive_sha256_status"],
        selected["manifests"]["patches"],
        selected["manifests"]["native_artifacts"],
        selected["manifests"]["extension_exclusions"],
    )
    for value in fields:
        if not isinstance(value, str) or any(char in value for char in "\r\n\t"):
            fail("release metadata contains an invalid control character")
    return fields


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Resolve pinned, complete VS Code Server releases from the catalog."
    )
    parser.add_argument("--version", help="release version (defaults to catalog default_release)")
    parser.add_argument("--catalog", type=Path, default=DEFAULT_RELEASE_CATALOG)
    parser.add_argument(
        "--all-complete", action="store_true",
        help="emit every complete release as a tab-separated row, with a final default marker",
    )
    parser.add_argument(
        "--bundle-version", action="store_true",
        help="emit the highest numeric VS Code version among complete releases",
    )
    args = parser.parse_args()
    catalog_path = args.catalog.resolve()

    if args.bundle_version:
        if args.version is not None or args.all_complete:
            parser.error("--bundle-version cannot be combined with --version or --all-complete")
        versions = [release["version"] for release in load_complete_releases(catalog_path)]
        parsed = []
        for value in versions:
            if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", value):
                fail(f"complete release version is not numeric x.y.z: {value!r}")
            parsed.append((tuple(int(part) for part in value.split(".")), value))
        sys.stdout.write(max(parsed)[1] + "\n")
        return

    if args.all_complete:
        if args.version is not None:
            parser.error("--version cannot be combined with --all-complete")
        try:
            catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as exc:
            fail(f"cannot read {catalog_path}: {exc}")
        default_version = catalog.get("default_release") if isinstance(catalog, dict) else None
        for release in load_complete_releases(catalog_path):
            fields = _release_fields(release) + ("true" if release["version"] == default_version else "false",)
            sys.stdout.write("\t".join(fields) + "\n")
        return

    selected = load_selected_release(args.version, catalog_path)
    sys.stdout.write("\n".join(_release_fields(selected)) + "\n")


if __name__ == "__main__":
    main()
