#!/usr/bin/env bash
set -Eeuo pipefail

# Regression test for the dpkg-deb options used by the packaging stage.
#
# The package build aborted with
#
#   dpkg-deb: error: unknown option --compression=xz
#
# dpkg-deb selects the compression type with -Z<type>. The published Termux
# dpkg 1.22.6-5 and Debian dpkg 1.21.22 support --root-owner-group,
# --uniform-compression and --threads-max, but no --compression long option.
#
# The test parses the help output of the installed dpkg-deb and compares it
# with every option that the build uses, so an unsupported option fails here
# instead of in the package build.

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
command -v dpkg-deb >/dev/null 2>&1 || {
  echo 'ERROR: dpkg-deb is required for the option check' >&2
  exit 1
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

dpkg-deb --help > "$TMP/help" 2>&1 || true
python3 - "$TMP/help" \
  "$ROOT/packaging/build-deb.sh" \
  "$ROOT/ci/assemble-termux-runtime.sh" \
  "$ROOT/tools/check-termux-deb-prefix.sh" <<'PY'
import re
import sys

help_text = open(sys.argv[1], encoding="utf-8").read()

supported_long = set(re.findall(r"--(?:\[no-\])?([a-z0-9-]+)", help_text))
for name in re.findall(r"\[no-\]([a-z0-9-]+)", help_text):
    supported_long.add(name)
    supported_long.add("no-" + name)

supported_short = set(re.findall(r"(?:^|[\s,])-([A-Za-z?])", help_text, re.M))

def dpkg_deb_options(line):
    """Returns the option tokens of the dpkg-deb command in a shell line."""
    stripped = line.strip()
    if not stripped.startswith("dpkg-deb "):
        return []
    remainder = stripped[len("dpkg-deb "):]
    for separator in ("|", "&", ";", ">", "<", "(", ")"):
        index = remainder.find(separator)
        if index != -1:
            remainder = remainder[:index]
    tokens = []
    for token in remainder.split():
        if token.startswith("-"):
            tokens.append(token)
        elif token.startswith('"') or token.startswith("'"):
            continue
        else:
            # The first operand ends the option list.
            break
    return tokens


failed = False
for script in sys.argv[2:]:
    for number, line in enumerate(open(script, encoding="utf-8"), start=1):
        for token in dpkg_deb_options(line):
            if token.startswith("--"):
                name = token[2:].split("=", 1)[0]
                if name not in supported_long:
                    print(
                        f"ERROR: {script}:{number} uses the unsupported dpkg-deb option --{name}",
                        file=sys.stderr,
                    )
                    failed = True
            elif token.startswith("-") and len(token) > 1 and not token.startswith("--"):
                for letter in token[1:]:
                    if letter.isalpha() and letter not in supported_short:
                        print(
                            f"ERROR: {script}:{number} uses the unsupported dpkg-deb option -{letter}",
                            file=sys.stderr,
                        )
                        failed = True

if failed:
    raise SystemExit(1)
print(
    "PASS: every dpkg-deb option used by the packaging stage is supported by the installed dpkg-deb"
)
PY
