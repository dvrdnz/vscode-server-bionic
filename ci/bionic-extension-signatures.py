#!/usr/bin/env python3
"""Disable VSIX signature verification for the Bionic server profile.

The upstream service's documented "not executed" result is undefined. Returning
that result directly keeps extension installation flowing without loading
@vscode/vsce-sign. The workbench setting is also changed to default false so
its UI matches the Bionic product behavior.
"""
from __future__ import annotations

import argparse
import json
import re
import shutil
import sys
from pathlib import Path

SERVICE = Path("out/vs/platform/extensionManagement/node/extensionSignatureVerificationService.js")
SCHEMA = Path("out/vs/workbench/contrib/extensions/browser/extensions.contribution.js")
PACKAGE = Path("node_modules/@vscode/vsce-sign")
BINARY = PACKAGE / "bin/vsce-sign"
SERVICE_MARKER = "BIONIC: extension signature verification is disabled"
SCHEMA_MARKER = "BIONIC: signature verification is not required"


def fail(message: str) -> None:
    raise SystemExit(f"ERROR: Bionic extension-signature policy: {message}")


def safe_path(root: Path, rel: Path, *, must_exist: bool = True) -> Path:
    current = root
    for part in rel.parts:
        current = current / part
        if current.is_symlink():
            fail(f"symlink in controlled path: {rel.as_posix()}")
    try:
        current.resolve(strict=must_exist).relative_to(root.resolve(strict=True))
    except (OSError, ValueError) as exc:
        fail(f"path is missing or escapes server root: {rel.as_posix()} ({exc})")
    return current


def brace_end(text: str, opening: int) -> int:
    """Return matching JS closing brace, ignoring strings and comments."""
    depth = 0
    i = opening
    state = "code"
    quote = ""
    while i < len(text):
        ch = text[i]
        nxt = text[i + 1] if i + 1 < len(text) else ""
        if state == "line-comment":
            if ch == "\n":
                state = "code"
        elif state == "block-comment":
            if ch == "*" and nxt == "/":
                state = "code"
                i += 1
        elif state == "string":
            if ch == "\\":
                i += 1
            elif ch == quote:
                state = "code"
        else:
            if ch == "/" and nxt == "/":
                state = "line-comment"
                i += 1
            elif ch == "/" and nxt == "*":
                state = "block-comment"
                i += 1
            elif ch in ("'", '"', "`"):
                state = "string"
                quote = ch
            elif ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    return i
        i += 1
    fail("unterminated JavaScript object/method body")


def method_bounds(text: str) -> tuple[int, int, str]:
    matches = list(re.finditer(r"(?m)^(?P<indent>[ \t]*)async\s+verify\s*\(", text))
    if len(matches) != 1:
        fail(f"expected exactly one compiled async verify() method, found {len(matches)}")
    match = matches[0]
    paren = text.find("(", match.start())
    depth = 0
    i = paren
    quote = ""
    while i < len(text):
        ch = text[i]
        if quote:
            if ch == "\\":
                i += 1
            elif ch == quote:
                quote = ""
        elif ch in ("'", '"', "`"):
            quote = ch
        elif ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                break
        i += 1
    if depth != 0:
        fail("cannot parse verify() parameter list")
    i += 1
    while i < len(text) and text[i].isspace():
        i += 1
    if i >= len(text) or text[i] != "{":
        fail("compiled verify() method has unexpected syntax")
    end = brace_end(text, i)
    body = text[i + 1:end]
    return i, end, match.group("indent")


def patch_service(path: Path) -> None:
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as exc:
        fail(f"cannot read upstream signature service: {exc}")
    if SERVICE_MARKER in text:
        fail("signature service is already patched; refusing a second application")
    opening, closing, indent = method_bounds(text)
    body = text[opening + 1:closing]
    if "this.vsceSign()" not in body or "module.verify(" not in body:
        fail("verify() does not match the reviewed upstream vsce-sign call chain")
    insertion = f"\n{indent}\treturn void 0; // {SERVICE_MARKER}"
    patched = text[:opening + 1] + insertion + text[opening + 1:]
    path.write_text(patched, encoding="utf-8", newline="")
    verify_service(path)


def verify_service(path: Path) -> None:
    text = path.read_text(encoding="utf-8")
    if text.count(SERVICE_MARKER) != 1:
        fail("signature service does not contain exactly one Bionic no-verification marker")
    opening, closing, _ = method_bounds(text)
    body = text[opening + 1:closing]
    first = body.lstrip()
    if not first.startswith(f"return void 0; // {SERVICE_MARKER}"):
        fail("verify() does not return the documented not-executed result before loading vsce-sign")


def schema_object_bounds(text: str) -> tuple[int, int]:
    matches = list(re.finditer(r"VerifyExtensionSignatureConfigKey", text))
    if len(matches) != 1:
        fail(f"expected one compiled VerifyExtensionSignatureConfigKey reference, found {len(matches)}")
    colon = text.find(":", matches[0].end())
    opening = text.find("{", colon + 1)
    if colon < 0 or opening < 0:
        fail("cannot locate extension signature configuration schema object")
    return opening, brace_end(text, opening)


def patch_schema(path: Path) -> None:
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as exc:
        fail(f"cannot read extension configuration schema: {exc}")
    if SCHEMA_MARKER in text:
        fail("extension signature schema is already patched; refusing a second application")
    opening, closing = schema_object_bounds(text)
    obj = text[opening + 1:closing]
    matches = list(re.finditer(r"\bdefault\s*:\s*true\b", obj))
    if len(matches) != 1:
        fail(f"expected one default:true in the signature setting schema, found {len(matches)}")
    match = matches[0]
    replacement = "default: false /* " + SCHEMA_MARKER + " */"
    obj = obj[:match.start()] + replacement + obj[match.end():]
    text = text[:opening + 1] + obj + text[closing:]
    path.write_text(text, encoding="utf-8", newline="")
    verify_schema(path)


def verify_schema(path: Path) -> None:
    text = path.read_text(encoding="utf-8")
    if text.count(SCHEMA_MARKER) != 1:
        fail("signature setting schema does not contain exactly one Bionic default marker")
    opening, closing = schema_object_bounds(text)
    obj = text[opening + 1:closing]
    if not re.search(r"\bdefault\s*:\s*false\s*/\* " + re.escape(SCHEMA_MARKER) + r" \*/", obj):
        fail("extensions.verifySignature default is not false")


def package_metadata(root: Path) -> tuple[Path, dict]:
    package = safe_path(root, PACKAGE)
    metadata_path = safe_path(root, PACKAGE / "package.json")
    try:
        metadata = json.loads(metadata_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        fail(f"cannot read vsce-sign package metadata: {exc}")
    if metadata.get("name") != "@vscode/vsce-sign":
        fail("package identity mismatch; refusing to remove package")
    if not isinstance(metadata.get("version"), str) or not metadata["version"]:
        fail("vsce-sign package version is missing")
    return package, metadata


def apply(root: Path) -> None:
    service = safe_path(root, SERVICE)
    schema = safe_path(root, SCHEMA)
    package, metadata = package_metadata(root)
    binary = safe_path(root, BINARY)
    if not binary.is_file():
        fail("upstream vsce-sign binary is missing before native artifact policy")
    patch_service(service)
    patch_schema(schema)
    print(f"SIGNATURE_VERIFICATION_DISABLED package_version={metadata['version']}")


def remove_package(root: Path) -> None:
    service = safe_path(root, SERVICE)
    schema = safe_path(root, SCHEMA)
    verify_service(service)
    verify_schema(schema)
    package, metadata = package_metadata(root)
    binary = root / BINARY
    if binary.exists() or binary.is_symlink():
        fail("vsce-sign ELF still exists; native artifact policy must remove it before package pruning")
    shutil.rmtree(package)
    if package.exists() or package.is_symlink():
        fail("vsce-sign package directory remains after removal")
    print(f"VSCE_SIGN_PACKAGE_REMOVED name=@vscode/vsce-sign version={metadata['version']}")


def verify(root: Path) -> None:
    verify_service(safe_path(root, SERVICE))
    verify_schema(safe_path(root, SCHEMA))
    package = root / PACKAGE
    if package.exists() or package.is_symlink():
        fail("@vscode/vsce-sign package is still present in the Bionic payload")
    print("PASS: extension signature verification is disabled and vsce-sign is absent")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("server_root", type=Path)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--apply", action="store_true")
    mode.add_argument("--remove-package", action="store_true")
    mode.add_argument("--verify", action="store_true")
    args = parser.parse_args()
    root = args.server_root.resolve(strict=True)
    if not root.is_dir():
        fail("server root is not a directory")
    if args.apply:
        apply(root)
    elif args.remove_package:
        remove_package(root)
    else:
        verify(root)


if __name__ == "__main__":
    main()
