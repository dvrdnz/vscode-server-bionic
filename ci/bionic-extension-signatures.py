#!/usr/bin/env python3
"""Force extension signature verification off in the bundled VS Code server.

The server archive ships the server process as out/server-main.js, not as the
loose TypeScript workbench modules. The server-side ExtensionManagementService
passes a boolean to ExtensionsDownloader.download() and later uses that same
boolean when deciding whether a missing verification result is fatal. We set
that exact local variable to false immediately before the call, so both the
verification operation and its later rejection branch are disabled regardless
of the client's extensions.verifySignature setting.

The patch is deliberately fail-closed: it requires one compiled
async downloadExtension() method, one downloader call in that method, and a
simple identifier as the third argument. No package is removed until the
consumer patch is verified.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import stat
import tempfile
from pathlib import Path

BUNDLE = Path("out/server-main.js")
PACKAGE = Path("node_modules/@vscode/vsce-sign")
BINARY = PACKAGE / "bin/vsce-sign"
MARKER = "BIONIC: extension signature verification is disabled"

# The compiled bundle declares the awaited downloader result with a
# destructuring pattern and without a space after the keyword, for example
#
#   let{location:s,verificationStatus:a}=await this.extensionsDownloader.download(...)
#
# The upstream 1.148.0 bundle is minified, so the declaration shape cannot be
# assumed to be "const result = await ...".
AWAITED_DECLARATION = re.compile(
    r"\b(?:const|let|var)\s*(\{[^;{}]*\}|\[[^;\[\]]*\]|[A-Za-z_$][A-Za-z0-9_$]*)\s*=\s*await\s*$"
)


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


def skip_quoted(text: str, index: int) -> int:
    quote = text[index]
    index += 1
    while index < len(text):
        ch = text[index]
        if ch == "\\":
            index += 2
            continue
        if ch == quote:
            return index + 1
        if quote == "`" and ch == "$" and index + 1 < len(text) and text[index + 1] == "{":
            fail("template interpolation inside the target method is not supported by the delimiter scanner")
        index += 1
    fail("unterminated JavaScript string in server-main bundle")


def matching_delimiter(text: str, opening: int, left: str, right: str) -> int:
    depth = 0
    i = opening
    while i < len(text):
        ch = text[i]
        nxt = text[i + 1] if i + 1 < len(text) else ""
        if ch == "/" and nxt == "/":
            i += 2
            while i < len(text) and text[i] != "\n":
                i += 1
            continue
        if ch == "/" and nxt == "*":
            end = text.find("*/", i + 2)
            if end < 0:
                fail("unterminated JavaScript block comment in server-main bundle")
            i = end + 2
            continue
        if ch in ("'", '"', "`"):
            i = skip_quoted(text, i)
            continue
        if ch == left:
            depth += 1
        elif ch == right:
            depth -= 1
            if depth == 0:
                return i
        i += 1
    fail(f"unbalanced JavaScript {left}{right} delimiters in server-main bundle")


def split_arguments(text: str, opening: int) -> tuple[int, list[tuple[int, int]]]:
    closing = matching_delimiter(text, opening, "(", ")")
    spans: list[tuple[int, int]] = []
    start = opening + 1
    paren = bracket = brace = 0
    i = start
    while i < closing:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < closing else ""
        if ch == "/" and nxt == "/":
            i += 2
            while i < closing and text[i] != "\n":
                i += 1
            continue
        if ch == "/" and nxt == "*":
            end = text.find("*/", i + 2, closing)
            if end < 0:
                fail("unterminated JavaScript block comment in downloader arguments")
            i = end + 2
            continue
        if ch in ("'", '"', "`"):
            i = skip_quoted(text, i)
            continue
        if ch == "(":
            paren += 1
        elif ch == ")":
            paren -= 1
        elif ch == "[":
            bracket += 1
        elif ch == "]":
            bracket -= 1
        elif ch == "{":
            brace += 1
        elif ch == "}":
            brace -= 1
        elif ch == "," and paren == bracket == brace == 0:
            spans.append((start, i))
            start = i + 1
        if min(paren, bracket, brace) < 0:
            fail("unbalanced nested expression in downloader arguments")
        i += 1
    if start < closing or spans:
        spans.append((start, closing))
    return closing, spans


def verify_mutable_flag(text: str, method_open_brace: int, call_open: int, variable: str, parameters: list[tuple[int, int]]) -> None:
    parameter_names = set()
    for start, end in parameters:
        parameter = text[start:end].strip()
        match = re.fullmatch(r"(?:\.\.\.)?([A-Za-z_$][A-Za-z0-9_$]*)(?:\s*=.*)?", parameter)
        if match:
            parameter_names.add(match.group(1))
    prefix = text[method_open_brace + 1:call_open]
    declarations = [
        match.group(1)
        for match in re.finditer(r"\b(const|let|var)\s+([A-Za-z_$][A-Za-z0-9_$]*)\b", prefix)
        if match.group(2) == variable
    ]
    if "const" in declarations:
        fail(f"downloader verification flag {variable!r} is const and cannot be forced off")
    if variable in parameter_names:
        return
    fail(f"cannot prove downloader verification flag {variable!r} is a mutable method parameter")


def declaration_binds(pattern: str, variable: str) -> bool:
    """Reports whether the declared pattern binds the given variable.

    The forced assignment is inserted immediately before the declaration, so a
    declaration that binds the verification flag itself would be in its
    temporal dead zone and the assignment would abort the method at runtime.
    """
    text = pattern.strip()
    if text.startswith("{") and text.endswith("}"):
        return re.search(rf"\b{re.escape(variable)}\b", text) is not None
    if text.startswith("[") and text.endswith("]"):
        return re.search(rf"\b{re.escape(variable)}\b", text) is not None
    if re.fullmatch(r"[A-Za-z_$][A-Za-z0-9_$]*", text):
        return text == variable
    return True


def find_download_method(text: str) -> tuple[int, int, int, int, str, list[tuple[int, int]]]:
    if MARKER in text:
        fail("server-main bundle is already patched; refusing a second application")
    candidates: list[tuple[int, int, int, int, str, list[tuple[int, int]]]] = []
    for match in re.finditer(r"\basync\s+downloadExtension\s*\(", text):
        method_open_paren = text.find("(", match.start())
        method_close_paren = matching_delimiter(text, method_open_paren, "(", ")")
        _, parameters = split_arguments(text, method_open_paren)
        method_open_brace = method_close_paren + 1
        while method_open_brace < len(text) and text[method_open_brace].isspace():
            method_open_brace += 1
        if method_open_brace >= len(text) or text[method_open_brace] != "{":
            continue
        method_close_brace = matching_delimiter(text, method_open_brace, "{", "}")
        calls = list(re.finditer(r"\bthis\.extensionsDownloader\.download\s*\(", text[method_open_brace + 1:method_close_brace]))
        if len(calls) != 1:
            continue
        call_open = method_open_brace + 1 + calls[0].start()
        call_close, args = split_arguments(text, text.find("(", call_open))
        if len(args) < 3:
            fail("ExtensionsDownloader.download() has fewer than three arguments")
        third_start, third_end = args[2]
        variable = text[third_start:third_end].strip()
        if not re.fullmatch(r"[A-Za-z_$][A-Za-z0-9_$]*", variable):
            fail(f"downloader verification argument is not a simple local identifier: {variable!r}")
        suffix = text[call_close + 1:method_close_brace]
        if "verificationStatus" not in suffix or not re.search(
            rf"(?:&&\s*{re.escape(variable)}\b|\b{re.escape(variable)}\s*&&)", suffix
        ):
            fail("downloader verification flag is not the gate in the verification-result rejection branch")
        if re.search(rf"\b{re.escape(variable)}\s*=(?!=)", suffix):
            fail("downloader verification flag is reassigned after the call; cannot guarantee the rejection branch stays disabled")
        prefix = text[method_open_brace + 1:call_open]
        statement = AWAITED_DECLARATION.search(prefix)
        if statement is None:
            fail("cannot locate the declaration that awaits ExtensionsDownloader.download()")
        if declaration_binds(statement.group(1), variable):
            fail(
                f"the awaited declaration binds the downloader verification flag {variable!r}; "
                "it cannot be forced off before its own declaration"
            )
        statement_start = method_open_brace + 1 + statement.start()
        verify_mutable_flag(text, method_open_brace, call_open, variable, parameters)
        candidates.append((method_open_brace, statement_start, call_open, call_close, variable, parameters))
    if len(candidates) != 1:
        fail(
            "expected exactly one compiled async downloadExtension() method with "
            f"one ExtensionsDownloader.download() call, found {len(candidates)}"
        )
    return candidates[0]


def verify_no_external_consumers(root: Path) -> None:
    out = safe_path(root, Path("out"))
    bundle = safe_path(root, BUNDLE)
    for candidate in out.rglob("*"):
        if candidate.is_symlink():
            fail(f"compiled server output contains an unreviewed symlink: {candidate.relative_to(root)}")
        if not candidate.is_file() or candidate == bundle or candidate.suffix not in {".js", ".cjs", ".mjs"}:
            continue
        try:
            source = candidate.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError) as exc:
            fail(f"cannot inspect compiled server module {candidate.relative_to(root)}: {exc}")
        if "@vscode/vsce-sign" in source or re.search(r"\bvsceSign\s*\(", source):
            fail(f"unreviewed signature-package consumer exists outside server-main.js: {candidate.relative_to(root)}")


def patch_bundle(path: Path) -> None:
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as exc:
        fail(f"cannot read compiled server bundle: {exc}")
    _, statement_start, _, _, variable, _ = find_download_method(text)
    insertion = f"{variable}=false;/* {MARKER} */"
    patched = text[:statement_start] + insertion + text[statement_start:]
    mode = stat.S_IMODE(path.stat().st_mode)
    fd, temporary_name = tempfile.mkstemp(prefix=path.name + ".bionic-", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as stream:
            stream.write(patched)
        os.chmod(temporary_name, mode)
        os.replace(temporary_name, path)
    except BaseException:
        try:
            os.unlink(temporary_name)
        except FileNotFoundError:
            pass
        raise
    verify_bundle(path)


def verify_bundle(path: Path) -> None:
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as exc:
        fail(f"cannot read compiled server bundle: {exc}")
    if text.count(MARKER) != 1:
        fail("server bundle does not contain exactly one Bionic signature-policy marker")
    matches = list(re.finditer(r"\basync\s+downloadExtension\s*\(", text))
    valid = 0
    for match in matches:
        method_open_paren = text.find("(", match.start())
        method_close_paren = matching_delimiter(text, method_open_paren, "(", ")")
        _, parameters = split_arguments(text, method_open_paren)
        method_open_brace = method_close_paren + 1
        while method_open_brace < len(text) and text[method_open_brace].isspace():
            method_open_brace += 1
        if method_open_brace >= len(text) or text[method_open_brace] != "{":
            continue
        method_close_brace = matching_delimiter(text, method_open_brace, "{", "}")
        body = text[method_open_brace + 1:method_close_brace]
        calls = list(re.finditer(r"\bthis\.extensionsDownloader\.download\s*\(", body))
        if len(calls) != 1:
            continue
        call_open = method_open_brace + 1 + calls[0].start()
        call_open_paren = text.find("(", call_open)
        call_close, args = split_arguments(text, call_open_paren)
        if len(args) < 3:
            continue
        third_start, third_end = args[2]
        variable = text[third_start:third_end].strip()
        verify_mutable_flag(text, method_open_brace, call_open, variable, parameters)
        marker_assignment = f"{variable}=false;/* {MARKER} */"
        prefix = text[method_open_brace + 1:call_open]
        statement = AWAITED_DECLARATION.search(prefix)
        if statement is not None and not declaration_binds(statement.group(1), variable):
            statement_start = statement.start()
            before_statement = prefix[:statement_start]
            suffix = text[call_close + 1:method_close_brace]
            if (re.fullmatch(r"[A-Za-z_$][A-Za-z0-9_$]*", variable)
                    and before_statement.endswith(marker_assignment)
                    and "verificationStatus" in suffix
                    and re.search(rf"(?:&&\s*{re.escape(variable)}\b|\b{re.escape(variable)}\s*&&)", suffix)
                    and not re.search(rf"\b{re.escape(variable)}\s*=(?!=)", suffix)):
                valid += 1
    if valid != 1:
        fail("downloadExtension() does not force the downloader and rejection flag to false")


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
    bundle = safe_path(root, BUNDLE)
    verify_no_external_consumers(root)
    package, metadata = package_metadata(root)
    binary = package / "bin" / "vsce-sign"
    bin_directory = package / "bin"
    if bin_directory.is_symlink():
        fail("vsce-sign bin directory is a symlink; refusing signature-policy application")
    if not bin_directory.is_dir():
        fail("vsce-sign bin directory is missing after native artifact policy")
    if binary.exists() or binary.is_symlink():
        fail("native artifact policy must remove the vsce-sign ELF before the signature call-site patch")
    patch_bundle(bundle)
    print(f"SIGNATURE_VERIFICATION_DISABLED package_version={metadata['version']} target={BUNDLE.as_posix()}")


def remove_package(root: Path) -> None:
    verify_bundle(safe_path(root, BUNDLE))
    package, metadata = package_metadata(root)
    bin_directory = package / "bin"
    if bin_directory.is_symlink():
        fail("vsce-sign bin directory is a symlink; refusing package removal")
    if not bin_directory.is_dir():
        fail("vsce-sign bin directory is missing before package removal")
    binary = root / BINARY
    if binary.exists() or binary.is_symlink():
        fail("vsce-sign ELF still exists; native artifact policy must remove it before package pruning")
    shutil.rmtree(package)
    if package.exists() or package.is_symlink():
        fail("vsce-sign package directory remains after removal")
    print(f"VSCE_SIGN_PACKAGE_REMOVED name=@vscode/vsce-sign version={metadata['version']}")


def verify(root: Path) -> None:
    verify_bundle(safe_path(root, BUNDLE))
    package = root / PACKAGE
    if package.exists() or package.is_symlink():
        fail("@vscode/vsce-sign package is still present in the Bionic payload")
    print("PASS: server-side signature verification is forced off and vsce-sign is absent")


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
