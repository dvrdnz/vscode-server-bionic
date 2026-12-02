#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
source "$ROOT/ci/toolchain-lock.sh"
TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT

LOCK="$ROOT/ci/toolchain.lock.json"
vscode_bionic_verify_toolchain_lock "$LOCK"
cp "$LOCK" "$TMP/tampered.json"
printf "\nnot-json\n" >> "$TMP/tampered.json"
if vscode_bionic_verify_toolchain_lock "$TMP/tampered.json" >/dev/null 2>&1; then
  echo "ERROR: modified toolchain lock passed byte-integrity verification" >&2; exit 1
fi
EXPECTED_IMAGE='termux/termux-docker:aarch64'
EXPECTED_DIGEST='sha256:45aedb5a8c0a69fb21d43132c79e6ae4bcd9b4d857213453e98825878cc47d9a'
EXPECTED_STD='1.100.1'
EXPECTED_RUSTC='1.100.1'
EXPECTED_GETCONF='0.6-1'
EXPECTED_NODE='24.22.3'
EXPECTED_REPOSITORY='https://packages-cf.termux.dev/apt/termux-main stable main'

# The early lock reader must work with no Python executable available.
mkdir -p "$TMP/no-python"
ORIGINAL_PATH="$PATH"
PATH="$TMP/no-python"
if command -v python3 >/dev/null 2>&1; then
  echo 'ERROR: test PATH unexpectedly exposes python3' >&2
  exit 1
fi
[[ "$(vscode_bionic_get_termux_image_ref "$LOCK")" == "$EXPECTED_IMAGE@$EXPECTED_DIGEST" ]]
[[ "$(vscode_bionic_get_rust_std_version "$LOCK")" == "$EXPECTED_STD" ]]
[[ "$(vscode_bionic_lock_get_string "$LOCK" build_tools rustc)" == "$EXPECTED_RUSTC" ]]
[[ "$(vscode_bionic_lock_get_string "$LOCK" termux_packages getconf)" == "$EXPECTED_GETCONF" ]]
PATH="$ORIGINAL_PATH"

# Termux package names contain hyphens. The early reader runs before Python
# exists and has to read them, otherwise the package pin preflight aborts with
# "invalid toolchain lock section/key".
[[ "$(vscode_bionic_lock_get_string "$LOCK" termux_packages nodejs-lts)" == "$EXPECTED_NODE" ]] || {
  printf 'ERROR: the early lock reader rejects a hyphenated Termux package name\n' >&2
  exit 1
}
[[ "$(vscode_bionic_get_termux_repository "$LOCK")" == "$EXPECTED_REPOSITORY" ]] || {
  printf 'ERROR: the early lock reader does not return the pinned Termux repository\n' >&2
  exit 1
}
for invalid_key in 'nodejs lts' 'nodejs.lts' 'nodejs/lts' 'nodejs*' ''; do
  if vscode_bionic_lock_get_string "$LOCK" termux_packages "$invalid_key" >/dev/null 2>&1; then
    printf 'ERROR: the early lock reader accepted an invalid key: %s\n' "$invalid_key" >&2
    exit 1
  fi
done

cat > "$TMP/valid.json" <<'JSON'
{
  "other": {
    "image": "must-not-be-selected"
  },
  "termux_container": {
    "image": "termux/termux-docker:aarch64",
    "digest": "sha256:45aedb5a8c0a69fb21d43132c79e6ae4bcd9b4d857213453e98825878cc47d9a"
  },
  "build_tools": {
    "rustc": "1.100.1",
    "rust_std_aarch64_linux_android": "1.100.1"
  },
  "termux_packages": {
    "getconf": "0.6-1",
    "nodejs-lts": "24.22.3"
  }
}
JSON
[[ "$(vscode_bionic_lock_get_string "$TMP/valid.json" termux_container image)" == "$EXPECTED_IMAGE" ]]
[[ "$(vscode_bionic_get_termux_image_ref "$TMP/valid.json")" == "$EXPECTED_IMAGE@$EXPECTED_DIGEST" ]]
[[ "$(vscode_bionic_get_rust_std_version "$TMP/valid.json")" == "$EXPECTED_STD" ]]
[[ "$(vscode_bionic_lock_get_string "$TMP/valid.json" build_tools rustc)" == "$EXPECTED_RUSTC" ]]
[[ "$(vscode_bionic_lock_get_string "$TMP/valid.json" termux_packages getconf)" == "$EXPECTED_GETCONF" ]]
[[ "$(vscode_bionic_lock_get_string "$TMP/valid.json" termux_packages nodejs-lts)" == "$EXPECTED_NODE" ]]

rejects() {
  local file="$1" section="$2" key="$3"
  if vscode_bionic_lock_get_string "$file" "$section" "$key" >/dev/null 2>&1; then
    printf 'ERROR: malformed lock accepted (%s.%s)\n' "$section" "$key" >&2
    exit 1
  fi
}

cat > "$TMP/duplicate-section.json" <<'JSON'
{
  "termux_container": {
    "image": "one",
    "digest": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  },
  "termux_container": {
    "image": "two",
    "digest": "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  }
}
JSON
rejects "$TMP/duplicate-section.json" termux_container image

cat > "$TMP/duplicate-key.json" <<'JSON'
{
  "termux_container": {
    "image": "one",
    "image": "two",
    "digest": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  }
}
JSON
rejects "$TMP/duplicate-key.json" termux_container image

cat > "$TMP/malformed-duplicate-key.json" <<'JSON'
{
  "termux_container": {
    "image": "termux/termux-docker:aarch64",
    "image": 17,
    "digest": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  }
}
JSON
rejects "$TMP/malformed-duplicate-key.json" termux_container image

cat > "$TMP/escaped-value.json" <<'JSON'
{
  "termux_container": {
    "image": "termux\\/termux-docker:aarch64",
    "digest": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  }
}
JSON
rejects "$TMP/escaped-value.json" termux_container image

cat > "$TMP/nested-value.json" <<'JSON'
{
  "termux_container": {
    "nested": {
      "image": "wrong"
    },
    "digest": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  }
}
JSON
rejects "$TMP/nested-value.json" termux_container image

rejects "$TMP/valid.json" missing_section image
rejects "$TMP/valid.json" termux_container missing_key

cat > "$TMP/plain-http-repository.json" <<'JSON'
{
  "termux_repository": {
    "url": "http://packages-cf.termux.dev/apt/termux-main",
    "suite": "stable",
    "component": "main"
  }
}
JSON
if vscode_bionic_get_termux_repository "$TMP/plain-http-repository.json" >/dev/null 2>&1; then
  printf 'ERROR: a plain-http Termux repository URL was accepted\n' >&2
  exit 1
fi

cat > "$TMP/bad-suite-repository.json" <<'JSON'
{
  "termux_repository": {
    "url": "https://packages-cf.termux.dev/apt/termux-main",
    "suite": "stable;rm -rf /",
    "component": "main"
  }
}
JSON
if vscode_bionic_get_termux_repository "$TMP/bad-suite-repository.json" >/dev/null 2>&1; then
  printf 'ERROR: an invalid Termux repository suite was accepted\n' >&2
  exit 1
fi

cat > "$TMP/bad-digest.json" <<'JSON'
{
  "termux_container": {
    "image": "termux/termux-docker:aarch64",
    "digest": "sha256:not-a-real-digest"
  }
}
JSON
if vscode_bionic_get_termux_image_ref "$TMP/bad-digest.json" >/dev/null 2>&1; then
  echo 'ERROR: malformed container digest was accepted' >&2
  exit 1
fi

cat > "$TMP/bad-rust-version.json" <<'JSON'
{
  "build_tools": {
    "rust_std_aarch64_linux_android": "latest"
  }
}
JSON
if vscode_bionic_get_rust_std_version "$TMP/bad-rust-version.json" >/dev/null 2>&1; then
  echo 'ERROR: malformed Rust std package version was accepted' >&2
  exit 1
fi
printf '%s\n' 'PASS: early toolchain lock parsing works without Python and rejects ambiguous/malformed lock data'
