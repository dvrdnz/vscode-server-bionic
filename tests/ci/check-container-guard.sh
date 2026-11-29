#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
source "$ROOT/ci/build-path-guards.sh"
TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT
EXPECTED='termux/termux-docker:aarch64@sha256:45aedb5a8c0a69fb21d43132c79e6ae4bcd9b4d857213453e98825878cc47d9a'
mkdir -p "$TMP/docker" "$TMP/podman/run" "$TMP/plain"
touch "$TMP/docker/.dockerenv" "$TMP/podman/run/.containerenv"

TERMUX_IMAGE="$EXPECTED" vscode_bionic_require_termux_container "$EXPECTED" "$TMP/docker"
TERMUX_IMAGE="$EXPECTED" vscode_bionic_require_termux_container "$EXPECTED" "$TMP/podman"

if TERMUX_IMAGE="$EXPECTED" vscode_bionic_require_termux_container "$EXPECTED" "$TMP/plain" >/dev/null 2>&1; then
  echo 'ERROR: accepted execution outside a container' >&2; exit 1
fi
if TERMUX_IMAGE='' vscode_bionic_require_termux_container "$EXPECTED" "$TMP/docker" >/dev/null 2>&1; then
  echo 'ERROR: accepted missing TERMUX_IMAGE' >&2; exit 1
fi
if TERMUX_IMAGE='termux/termux-docker:aarch64:latest' vscode_bionic_require_termux_container "$EXPECTED" "$TMP/docker" >/dev/null 2>&1; then
  echo 'ERROR: accepted a non-pinned container image' >&2; exit 1
fi
printf '%s\n' 'PASS: Docker/Podman marker and exact pinned TERMUX_IMAGE are required'
