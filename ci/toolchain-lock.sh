#!/usr/bin/env bash
set -Eeuo pipefail

# The early Termux bootstrap runs before Python is installed. Pin the complete
# lock-file bytes so malformed or modified JSON cannot trigger package changes.
VSCODE_BIONIC_TOOLCHAIN_LOCK_SHA256='3dd38ebb77cf116d4f67f3c3b74b8c3cf5cb940fa48c86b8f61c5982573a0905'

vscode_bionic_verify_toolchain_lock() {
  local lock_file="$1" actual
  [[ -f "$lock_file" && -r "$lock_file" ]] || {
    printf 'ERROR: toolchain lock is not readable: %s\n' "$lock_file" >&2
    return 1
  }
  command -v sha256sum >/dev/null 2>&1 || {
    printf '%s\n' 'ERROR: sha256sum is required to verify the toolchain lock' >&2
    return 1
  }
  actual="$(sha256sum "$lock_file")"
  actual="${actual%% *}"
  [[ "$actual" == "$VSCODE_BIONIC_TOOLCHAIN_LOCK_SHA256" ]] || {
    printf 'ERROR: toolchain lock SHA-256 mismatch: expected %s, got %s\n' \
      "$VSCODE_BIONIC_TOOLCHAIN_LOCK_SHA256" "$actual" >&2
    return 1
  }
}

# Read one simple JSON string from a direct member of a top-level object.
# This deliberately supports only the canonical lock-file shape used here:
# one object header per line and unescaped scalar string values. Anything
# ambiguous or structurally different fails closed before package operations.
vscode_bionic_lock_get_string() {
  local lock_file="$1" section="$2" key="$3"
  local line in_section=0 section_count=0 key_count=0 value=''
  local section_re key_re close_re

  [[ -f "$lock_file" && -r "$lock_file" ]] || {
    printf 'ERROR: toolchain lock is not readable: %s\n' "$lock_file" >&2
    return 1
  }
  [[ "$section" =~ ^[a-zA-Z0-9_]+$ ]] || {
    printf '%s\n' 'ERROR: invalid toolchain lock section/key' >&2
    return 1
  }
  # Termux package names contain hyphens, for example "nodejs-lts" and
  # "rust-std-aarch64-linux-android", so the key may contain them as well.
  # Everything else stays rejected, so a key can never act as a pattern.
  [[ "$key" =~ ^[a-zA-Z0-9_-]+$ ]] || {
    printf '%s\n' 'ERROR: invalid toolchain lock section/key' >&2
    return 1
  }

  # The repository lock is canonical two-space-indented JSON. Requiring the
  # exact top-level/member indentation avoids accepting nested objects with
  # the same key names. A formatting/schema change fails closed.
  section_re="^  \"${section}\"[[:space:]]*:[[:space:]]*\\{[[:space:]]*$"
  key_re="^    \"${key}\"[[:space:]]*:[[:space:]]*\"([^\"\\\\]*)\"[[:space:]]*,?[[:space:]]*$"
  close_re='^  }[[:space:]]*,?[[:space:]]*$'

  while IFS= read -r line || [[ -n "$line" ]]; do
    if (( ! in_section )) && [[ "$line" =~ $section_re ]]; then
      ((section_count += 1))
      if (( section_count != 1 )); then
        printf 'ERROR: duplicate toolchain lock section: %s\n' "$section" >&2
        return 1
      fi
      in_section=1
      continue
    fi

    if (( in_section )); then
      if [[ "$line" =~ $close_re ]]; then
        in_section=0
        continue
      fi
      if [[ "$line" == *'{'* || "$line" == *'}'* ]]; then
        printf 'ERROR: nested or malformed object in toolchain lock section: %s\n' "$section" >&2
        return 1
      fi
      if [[ "$line" =~ ^\ \ \ \ \"${key}\"[[:space:]]*: ]]; then
        if [[ ! "$line" =~ $key_re ]]; then
          printf 'ERROR: malformed toolchain lock value: %s.%s\n' "$section" "$key" >&2
          return 1
        fi
        ((key_count += 1))
        if (( key_count != 1 )); then
          printf 'ERROR: duplicate toolchain lock key: %s.%s\n' "$section" "$key" >&2
          return 1
        fi
        value="${BASH_REMATCH[1]}"
      fi
    fi
  done < "$lock_file"

  if (( in_section || section_count != 1 || key_count != 1 )) || [[ -z "$value" ]]; then
    printf 'ERROR: expected exactly one non-empty string at toolchain lock path %s.%s\n' "$section" "$key" >&2
    return 1
  fi

  printf '%s\n' "$value"
}

vscode_bionic_get_termux_image_ref() {
  local lock_file="$1" image digest
  image="$(vscode_bionic_lock_get_string "$lock_file" termux_container image)" || return 1
  digest="$(vscode_bionic_lock_get_string "$lock_file" termux_container digest)" || return 1
  [[ "$image" =~ ^[A-Za-z0-9._/-]+:[A-Za-z0-9._-]+$ ]] || {
    printf '%s\n' 'ERROR: toolchain lock contains an invalid Termux container image name' >&2
    return 1
  }
  [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || {
    printf '%s\n' 'ERROR: toolchain lock contains an invalid Termux container digest' >&2
    return 1
  }
  printf '%s@%s\n' "$image" "$digest"
}

vscode_bionic_get_termux_repository() {
  local lock_file="$1" url suite component
  url="$(vscode_bionic_lock_get_string "$lock_file" termux_repository url)" || return 1
  suite="$(vscode_bionic_lock_get_string "$lock_file" termux_repository suite)" || return 1
  component="$(vscode_bionic_lock_get_string "$lock_file" termux_repository component)" || return 1
  [[ "$url" =~ ^https://[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$ ]] || {
    printf 'ERROR: toolchain lock contains an invalid Termux repository URL\n' >&2
    return 1
  }
  [[ "$suite" =~ ^[a-z0-9][a-z0-9-]*$ ]] || {
    printf 'ERROR: toolchain lock contains an invalid Termux repository suite\n' >&2
    return 1
  }
  [[ "$component" =~ ^[a-z0-9][a-z0-9-]*$ ]] || {
    printf 'ERROR: toolchain lock contains an invalid Termux repository component\n' >&2
    return 1
  }
  printf '%s %s %s\n' "$url" "$suite" "$component"
}

vscode_bionic_get_rust_std_version() {
  local lock_file="$1" version
  version="$(vscode_bionic_lock_get_string "$lock_file" build_tools rust_std_aarch64_linux_android)" || return 1
  # Termux publishes the Android Rust standard library either as a plain
  # upstream version (1.100.1) or with a Termux revision suffix (1.100.0-1).
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9]+)?$ ]] || {
    printf '%s\n' 'ERROR: toolchain lock contains an invalid Android Rust std package version' >&2
    return 1
  }
  printf '%s\n' "$version"
}
