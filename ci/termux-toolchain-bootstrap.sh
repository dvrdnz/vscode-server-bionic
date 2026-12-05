#!/usr/bin/env bash

# Shared Termux/Bionic toolchain bootstrap and verification.
# This file is sourced by both the full runtime assembly and the standalone
# native-addon builder. Keep package resolution and common ABI checks here so
# both build paths use exactly the same repository, pins and verification.

vscode_bionic_termux_candidate_version() {
  local package="$1"
  apt-cache policy "$package" 2>/dev/null |
    sed -n 's/^[[:space:]]*Candidate: //p' |
    awk 'NR == 1 { print; exit }'
}

vscode_bionic_termux_published_versions() {
  # apt-cache madison pads fields to fixed widths. Split on the pipe and trim
  # the version field instead of relying on whitespace-separated positions.
  apt-cache madison "$1" 2>/dev/null |
    awk -F'|' '{ version=$2; gsub(/[[:space:]]/, "", version); if (version != "") print version }'
}

vscode_bionic_require_termux_published() {
  local package="$1" version="$2" available candidate published
  candidate="$(vscode_bionic_termux_candidate_version "$package")"
  available="$(vscode_bionic_termux_published_versions "$package" | grep -Fx "$version" || true)"
  if [[ -z "$available" ]]; then
    published="$(vscode_bionic_termux_published_versions "$package" | tr '\n' ' ')"
    printf 'ERROR: pinned Termux package %s=%s is not published in the pinned repository (candidate: %s; published: %s); update the pin in ci/toolchain.lock.json\n' \
      "$package" "$version" "${candidate:-none}" "${published:-none}" >&2
    return 1
  fi
}

vscode_bionic_runtime_source_get_string() {
  # The early bootstrap runs before Python is installed. Read one string from
  # the canonical runtime.source object using its exact indentation/path.
  # The runtime manifest schema deliberately keeps this object flat.
  local manifest="$1" key="$2"
  [[ -f "$manifest" && -r "$manifest" ]] || {
    printf 'ERROR: runtime manifest is not readable: %s\n' "$manifest" >&2
    return 1
  }
  [[ "$key" =~ ^[A-Za-z0-9_-]+$ ]] || {
    printf 'ERROR: invalid runtime source field: %s\n' "$key" >&2
    return 1
  }
  awk -v wanted_key="$key" '
    {
      indent = match($0, /[^ ]/) - 1
      if (indent < 0) next
      text = substr($0, indent + 1)
      level = indent / 2
      if (text ~ /^}[,]?[[:space:]]*$/) {
        for (i = level + 1; i <= 16; i++) delete object_path[i]
        next
      }
      if (text ~ /^"[A-Za-z0-9_-]+"[[:space:]]*:[[:space:]]*\{[[:space:]]*,?[[:space:]]*$/) {
        split(text, fields, "\"")
        object_path[level] = fields[2]
        for (i = level + 1; i <= 16; i++) delete object_path[i]
        next
      }
      if (text ~ /^"[A-Za-z0-9_-]+"[[:space:]]*:[[:space:]]*"[^"\\]*"[[:space:]]*,?[[:space:]]*$/) {
        split(text, fields, "\"")
        leaf_key = fields[2]
        value = fields[4]
        parent = ""
        for (i = 1; i < level; i++) parent = parent (i == 1 ? "" : ".") object_path[i]
        if (parent == "runtime.source" && leaf_key == wanted_key) {
          matches++
          selected = value
        }
      }
    }
    END {
      if (matches != 1 || selected == "" || index(selected, "\\") != 0) exit 1
      print selected
    }
  ' "$manifest"
}

vscode_bionic_prepare_pinned_node_deb() {
  local root="$1" node_version="$2" work_dir="$3"
  local manifest="$root/runtime/manifest/runtime.json"
  local package package_version package_arch package_file package_sha mirror
  local actual_package actual_version actual_arch node_deb expected_package_file

  package="$(vscode_bionic_runtime_source_get_string "$manifest" package)" || return 1
  package_version="$(vscode_bionic_runtime_source_get_string "$manifest" package_version)" || return 1
  package_arch="$(vscode_bionic_runtime_source_get_string "$manifest" package_architecture)" || return 1
  package_file="$(vscode_bionic_runtime_source_get_string "$manifest" package_file)" || return 1
  package_sha="$(vscode_bionic_runtime_source_get_string "$manifest" package_sha256)" || return 1
  mirror="$(vscode_bionic_runtime_source_get_string "$manifest" download_mirror)" || return 1

  [[ "$package" == nodejs-lts && "$package_version" == "$node_version" && "$package_arch" == aarch64 ]] || {
    printf 'ERROR: runtime manifest Node package identity differs from toolchain lock\n' >&2
    return 1
  }
  expected_package_file="pool/main/n/nodejs-lts/nodejs-lts_${package_version}_${package_arch}.deb"
  [[ "$package_file" == "$expected_package_file" ]] || {
    printf 'ERROR: runtime manifest Node package path does not match package identity: %s\n' "$package_file" >&2
    return 1
  }
  [[ "$package_sha" =~ ^[0-9a-f]{64}$ ]] || {
    printf 'ERROR: runtime manifest contains an invalid Node package SHA-256\n' >&2
    return 1
  }
  [[ "$mirror" =~ ^https://[A-Za-z0-9.-]+(/[A-Za-z0-9._/-]+)?$ && "$mirror" != *..* ]] || {
    printf 'ERROR: runtime manifest contains an invalid Node package mirror URL\n' >&2
    return 1
  }

  for command in curl dpkg-deb; do
    vscode_bionic_termux_need "$command" || return 1
  done

  node_deb="$work_dir/${package}_${package_version}_${package_arch}.deb"
  mkdir -p "$work_dir"
  rm -f "$node_deb"
  # The caller captures stdout as the package path; keep diagnostics on stderr.
  printf '\n==== Download the SHA-256-pinned Node package from the configured mirror ====\n' >&2
  curl --fail --location --retry 3 --retry-all-errors \
    "$mirror/$package_file" --output "$node_deb"
  printf '%s  %s\n' "$package_sha" "$node_deb" | sha256sum -c - >&2 || {
    printf 'ERROR: downloaded Node package SHA-256 mismatch: %s\n' "$node_deb" >&2
    return 1
  }

  actual_package="$(dpkg-deb -f "$node_deb" Package)" || return 1
  actual_version="$(dpkg-deb -f "$node_deb" Version)" || return 1
  actual_arch="$(dpkg-deb -f "$node_deb" Architecture)" || return 1
  [[ "$actual_package" == "$package" && "$actual_version" == "$package_version" && "$actual_arch" == "$package_arch" ]] || {
    printf 'ERROR: downloaded Node .deb metadata mismatch: expected %s %s %s; got %s %s %s\n' \
      "$package" "$package_version" "$package_arch" "$actual_package" "$actual_version" "$actual_arch" >&2
    return 1
  }

  printf '%s\n' "$node_deb"
}

vscode_bionic_tool_banner_version() {
  # Handles plain and Android-prefixed clang banners. Do not select a fixed
  # field: the Android toolchain build identity can precede "clang version".
  awk '{ if (match($0, /version [0-9][0-9.]*/)) { print substr($0, RSTART + 8, RLENGTH - 8); exit } }'
}

vscode_bionic_termux_need() {
  command -v "$1" >/dev/null 2>&1 || {
    printf 'ERROR: required Termux toolchain command is missing: %s\n' "$1" >&2
    return 1
  }
}

vscode_bionic_bootstrap_termux_toolchain() {
  local root="$1" prefix="$2" lock_file="$3"
  shift 3

  local repository repository_url repository_suite repository_component
  local package_spec package version installed_clang clang_banner clang_banner_version
  local rust_android_libdir crate node_binary node_deb
  local apt_dir node_package_work
  local -a pinned_packages install_packages

  [[ -d "$prefix/bin" ]] || {
    printf 'ERROR: Termux PREFIX is not available: %s\n' "$prefix" >&2
    return 1
  }
  source "$root/ci/toolchain-lock.sh"
  vscode_bionic_verify_toolchain_lock "$lock_file" || return 1

  for command in apt-get apt-cache sha256sum; do
    vscode_bionic_termux_need "$command" || return 1
  done

  # Export the resolved prefix consistently to both callers and their child
  # processes. The caller may have obtained it from TERMUX_SYSTEM_PREFIX.
  PREFIX="$prefix"
  export PREFIX

  VSCODE_BIONIC_NODE_VERSION="$(vscode_bionic_lock_get_string "$lock_file" termux_packages nodejs-lts)" || return 1
  VSCODE_BIONIC_ICU_VERSION="$(vscode_bionic_lock_get_string "$lock_file" termux_packages libicu)" || return 1
  VSCODE_BIONIC_NPM_VERSION="$(vscode_bionic_lock_get_string "$lock_file" termux_packages npm)" || return 1
  VSCODE_BIONIC_KRB5_VERSION="$(vscode_bionic_lock_get_string "$lock_file" termux_packages krb5)" || return 1
  VSCODE_BIONIC_CLANG_VERSION="$(vscode_bionic_lock_get_string "$lock_file" build_tools clang)" || return 1
  VSCODE_BIONIC_CLANG_BANNER_VERSION="$(vscode_bionic_lock_get_string "$lock_file" build_tools clang_banner_version)" || return 1
  VSCODE_BIONIC_RUST_VERSION="$(vscode_bionic_lock_get_string "$lock_file" build_tools rustc)" || return 1
  VSCODE_BIONIC_PYTHON_VERSION="$(vscode_bionic_lock_get_string "$lock_file" build_tools python)" || return 1
  VSCODE_BIONIC_CMAKE_VERSION="$(vscode_bionic_lock_get_string "$lock_file" build_tools cmake)" || return 1
  VSCODE_BIONIC_MAKE_VERSION="$(vscode_bionic_lock_get_string "$lock_file" build_tools make)" || return 1
  VSCODE_BIONIC_RUST_STD_ANDROID_VERSION="$(vscode_bionic_get_rust_std_version "$lock_file")" || return 1

  repository="$(vscode_bionic_get_termux_repository "$lock_file")" || return 1
  read -r repository_url repository_suite repository_component <<< "$repository"
  apt_dir="$prefix/etc/apt"
  mkdir -p "$apt_dir/sources.list.d"
  # Do not let the Termux package wrapper select a lagging random mirror.
  printf 'deb %s %s %s\n' "$repository_url" "$repository_suite" "$repository_component" > "$apt_dir/sources.list"
  rm -f "$apt_dir/sources.list.d/"*.list

  printf '\n==== Update the pinned Termux package index ====\n'
  apt-get update

  pinned_packages=(
    "libicu=$VSCODE_BIONIC_ICU_VERSION"
    "npm=$VSCODE_BIONIC_NPM_VERSION"
    "krb5=$VSCODE_BIONIC_KRB5_VERSION"
    "rust-std-aarch64-linux-android=$VSCODE_BIONIC_RUST_STD_ANDROID_VERSION"
  )
  # Callers may add narrowly scoped, explicitly version-pinned packages such
  # as getconf. Their publication check and installation happen in this same
  # transaction, but they remain outside the shared toolchain version policy.
  for package_spec in "$@"; do
    [[ "$package_spec" == *=* ]] || {
      printf 'ERROR: additional Termux package must be pinned as name=version: %s\n' "$package_spec" >&2
      return 1
    }
    package="${package_spec%%=*}"
    version="${package_spec#*=}"
    [[ "$package" =~ ^[a-z0-9][a-z0-9+.-]*$ && "$version" =~ ^[A-Za-z0-9.+:~_-]+$ ]] || {
      printf 'ERROR: invalid additional Termux package pin: %s\n' "$package_spec" >&2
      return 1
    }
    pinned_packages+=("$package_spec")
  done

  printf '\n==== Verify that every pinned Termux package version is published ====\n'
  for package_spec in "${pinned_packages[@]}"; do
    package="${package_spec%%=*}"
    version="${package_spec#*=}"
    vscode_bionic_require_termux_published "$package" "$version" || return 1
  done

  # Install curl from the pinned Termux repository before fetching the
  # immutable Node package blob; curl is not guaranteed by the base image.
  apt-get install -y curl
  node_package_work="${TMPDIR:-$prefix/tmp}/vscode-bionic-node-package"
  node_deb="$(vscode_bionic_prepare_pinned_node_deb "$root" \
    "$VSCODE_BIONIC_NODE_VERSION" "$node_package_work")" || return 1

  install_packages=(
    "libicu=$VSCODE_BIONIC_ICU_VERSION"
    "npm=$VSCODE_BIONIC_NPM_VERSION"
    clang rust "rust-std-aarch64-linux-android=$VSCODE_BIONIC_RUST_STD_ANDROID_VERSION"
    python cmake make binutils git curl tar gzip dpkg openssl openssl-tool
    pkg-config xz-utils coreutils findutils grep sed gawk
    "krb5=$VSCODE_BIONIC_KRB5_VERSION" libc++
  )
  for package_spec in "${pinned_packages[@]:4}"; do
    install_packages+=("$package_spec")
  done

  printf '\n==== Install the shared pinned Termux/Bionic toolchain ====\n'
  apt-get install -y --allow-downgrades "$node_deb" "${install_packages[@]}"

  for command in node npm rustc cargo clang clang++ python3 cmake make readelf dpkg-query dpkg sha256sum awk sed grep; do
    vscode_bionic_termux_need "$command" || return 1
  done
  [[ "$(dpkg --print-architecture)" == aarch64 ]] || {
    printf '%s\n' 'ERROR: Termux package architecture must be aarch64' >&2
    return 1
  }

  [[ "$(node --version)" == "v$VSCODE_BIONIC_NODE_VERSION" ]] || {
    printf 'ERROR: Node must be v%s, got %s\n' "$VSCODE_BIONIC_NODE_VERSION" "$(node --version)" >&2
    return 1
  }
  [[ "$(npm --version)" == "$VSCODE_BIONIC_NPM_VERSION" ]] || {
    printf 'ERROR: Termux npm must be %s, got %s\n' "$VSCODE_BIONIC_NPM_VERSION" "$(npm --version)" >&2
    return 1
  }
  [[ "$(dpkg-query -W -f='${Version}' nodejs-lts)" == "$VSCODE_BIONIC_NODE_VERSION" ]] || {
    printf '%s\n' 'ERROR: nodejs-lts package version mismatch' >&2
    return 1
  }
  [[ "$(dpkg-query -W -f='${Version}' libicu)" == "$VSCODE_BIONIC_ICU_VERSION" ]] || {
    printf '%s\n' 'ERROR: libicu package version mismatch' >&2
    return 1
  }
  [[ "$(dpkg-query -W -f='${Version}' npm)" == "$VSCODE_BIONIC_NPM_VERSION" ]] || {
    printf '%s\n' 'ERROR: npm package version mismatch' >&2
    return 1
  }
  [[ "$(dpkg-query -W -f='${Version}' krb5)" == "$VSCODE_BIONIC_KRB5_VERSION" ]] || {
    printf '%s\n' 'ERROR: krb5 package version mismatch' >&2
    return 1
  }
  [[ "$(dpkg-query -W -f='${Version}' rust-std-aarch64-linux-android)" == "$VSCODE_BIONIC_RUST_STD_ANDROID_VERSION" ]] || {
    printf '%s\n' 'ERROR: Rust Android standard library package version mismatch' >&2
    return 1
  }
  for package_spec in "${pinned_packages[@]:4}"; do
    package="${package_spec%%=*}"
    version="${package_spec#*=}"
    [[ "$(dpkg-query -W -f='${Version}' "$package")" == "$version" ]] || {
      printf 'ERROR: %s package version mismatch\n' "$package" >&2
      return 1
    }
  done

  [[ "$(rustc --version | awk '{print $2}')" == "$VSCODE_BIONIC_RUST_VERSION" ]] || {
    printf 'ERROR: rustc must be %s\n' "$VSCODE_BIONIC_RUST_VERSION" >&2
    return 1
  }
  [[ "$(cargo --version | awk '{print $2}')" == "$VSCODE_BIONIC_RUST_VERSION" ]] || {
    printf 'ERROR: cargo must be %s\n' "$VSCODE_BIONIC_RUST_VERSION" >&2
    return 1
  }
  rust_android_libdir="$(rustc --print target-libdir --target aarch64-linux-android)" || return 1
  for crate in std core alloc; do
    compgen -G "$rust_android_libdir/lib$crate-*.rlib" >/dev/null || {
      printf 'ERROR: Rust Android target library missing: lib%s\n' "$crate" >&2
      return 1
    }
  done

  installed_clang="$(dpkg-query -W -f='${Version}' clang)"
  [[ "${installed_clang%%-*}" == "$VSCODE_BIONIC_CLANG_VERSION" ]] || {
    printf 'ERROR: clang package must be %s, got %s\n' "$VSCODE_BIONIC_CLANG_VERSION" "$installed_clang" >&2
    return 1
  }
  clang_banner="$(clang --version | sed -n '1p')"
  clang_banner_version="$(printf '%s\n' "$clang_banner" | vscode_bionic_tool_banner_version)"
  [[ "$clang_banner_version" == "$VSCODE_BIONIC_CLANG_BANNER_VERSION" ]] || {
    printf 'ERROR: clang banner must report %s, got %s: %s\n' "$VSCODE_BIONIC_CLANG_BANNER_VERSION" "${clang_banner_version:-none}" "$clang_banner" >&2
    return 1
  }
  [[ "$(python3 --version | awk '{print $2}')" == "$VSCODE_BIONIC_PYTHON_VERSION" ]] || {
    printf 'ERROR: Python must be %s\n' "$VSCODE_BIONIC_PYTHON_VERSION" >&2
    return 1
  }
  [[ "$(cmake --version | awk 'NR == 1 {print $3}')" == "$VSCODE_BIONIC_CMAKE_VERSION" ]] || {
    printf 'ERROR: CMake must be %s\n' "$VSCODE_BIONIC_CMAKE_VERSION" >&2
    return 1
  }
  [[ "$(make --version | awk 'NR == 1 {print $3}')" == "$VSCODE_BIONIC_MAKE_VERSION" ]] || {
    printf 'ERROR: GNU Make must be %s\n' "$VSCODE_BIONIC_MAKE_VERSION" >&2
    return 1
  }

  node_binary="$prefix/bin/node"
  [[ -x "$node_binary" && -f "$prefix/include/node/config.gypi" ]] || {
    printf '%s\n' 'ERROR: pinned Termux Node binary or headers are missing' >&2
    return 1
  }
  EXPECTED_NODE_SHA="$(python3 - "$root/runtime/manifest/runtime.json" <<'PY'
import json,sys
print(json.load(open(sys.argv[1], encoding='utf-8'))['runtime']['sha256'])
PY
  )" || return 1
  ACTUAL_NODE_SHA="$(sha256sum "$node_binary" | awk '{print $1}')"
  [[ "$ACTUAL_NODE_SHA" == "$EXPECTED_NODE_SHA" ]] || {
    printf 'ERROR: installed Node binary hash mismatch: expected %s got %s\n' "$EXPECTED_NODE_SHA" "$ACTUAL_NODE_SHA" >&2
    return 1
  }

  printf 'PASS: shared Termux toolchain matches ci/toolchain.lock.json\n'
}
