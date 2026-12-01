#!/usr/bin/env bash
set -Eeuo pipefail

vscode_bionic_resolve_path() {
  local value="$1"
  [[ "$value" == /* ]] || { printf 'ERROR: build path must be absolute: %s\n' "$value" >&2; return 1; }
  [[ "$value" != *'/../'* && "$value" != */.. && "$value" != *'/./'* && "$value" != */. ]] || {
    printf 'ERROR: build path contains dot components: %s\n' "$value" >&2
    return 1
  }
  realpath -m -- "$value"
}

vscode_bionic_guard_paths() {
  local root="$1" prefix="$2" tmpdir="$3" work="$4" stage="$5" out="$6"
  local resolved_root resolved_prefix resolved_tmpdir resolved_work resolved_stage resolved_out path
  resolved_root="$(realpath -e -- "$root")"
  resolved_prefix="$(realpath -m -- "$prefix")"
  resolved_tmpdir="$(vscode_bionic_resolve_path "$tmpdir")"
  resolved_work="$(vscode_bionic_resolve_path "$work")"
  resolved_stage="$(vscode_bionic_resolve_path "$stage")"
  resolved_out="$(vscode_bionic_resolve_path "$out")"

  case "$resolved_tmpdir" in
    "$resolved_prefix"/tmp|"$resolved_prefix"/tmp/*) ;;
    *) printf 'ERROR: TMPDIR must be PREFIX/tmp or its descendant: %s\n' "$resolved_tmpdir" >&2; return 1 ;;
  esac
  case "$resolved_root/" in
    "$resolved_tmpdir/"*) printf 'ERROR: TMPDIR contains source tree: %s\n' "$resolved_tmpdir" >&2; return 1 ;;
  esac
  case "$resolved_tmpdir/" in
    "$resolved_root/"*) printf 'ERROR: TMPDIR is inside source tree: %s\n' "$resolved_tmpdir" >&2; return 1 ;;
  esac

  # Assembly recursively removes WORK_DIR before creating fresh build inputs.
  # It must never be TMPDIR itself or an ancestor containing TMPDIR, otherwise
  # a caller-selected work path could erase pre-existing temporary user data.
  if [[ "$resolved_work" == "$resolved_tmpdir" ]]; then
    printf 'ERROR: WORK_DIR must not equal TMPDIR: %s\n' "$resolved_work" >&2
    return 1
  fi
  case "$resolved_tmpdir/" in
    "$resolved_work/"*)
      printf 'ERROR: WORK_DIR must not contain TMPDIR: work=%s tmp=%s\n' "$resolved_work" "$resolved_tmpdir" >&2
      return 1
      ;;
  esac

  [[ "$resolved_stage" == "$resolved_work/stage" ]] || {
    printf 'ERROR: STAGE_ROOT must be exactly WORK_DIR/stage (got %s)\n' "$resolved_stage" >&2
    return 1
  }

  for path in "$resolved_work" "$resolved_stage" "$resolved_out"; do
    case "$path" in
      "$resolved_prefix"/tmp/*) ;;
      *) printf 'ERROR: build paths must be descendants of Termux PREFIX/tmp: %s\n' "$path" >&2; return 1 ;;
    esac
    case "$path/" in
      "$resolved_root/"*) printf 'ERROR: build path is inside source tree: %s\n' "$path" >&2; return 1 ;;
    esac
    case "$resolved_root/" in
      "$path/"*) printf 'ERROR: build path contains source tree: %s\n' "$path" >&2; return 1 ;;
    esac
  done

  [[ "$resolved_out" != "$resolved_work" && "$resolved_out" != "$resolved_stage" ]] || {
    printf '%s\n' 'ERROR: OUT_DIR must be separate from WORK_DIR and STAGE_ROOT' >&2
    return 1
  }
  case "$resolved_work/" in
    "$resolved_out/"*) printf '%s\n' 'ERROR: WORK_DIR cannot contain OUT_DIR' >&2; return 1 ;;
  esac
  case "$resolved_out/" in
    "$resolved_work/"*) printf '%s\n' 'ERROR: OUT_DIR cannot contain WORK_DIR' >&2; return 1 ;;
  esac

  printf 'BUILD_PATHS_OK tmp=%s work=%s stage=%s out=%s\n' \
    "$resolved_tmpdir" "$resolved_work" "$resolved_stage" "$resolved_out"
}

vscode_bionic_require_termux_container() {
  local expected_image_ref="$1" marker_root="${2:-/}"

  if [[ ! -f "$marker_root/.dockerenv" && ! -f "$marker_root/run/.containerenv" ]]; then
    printf '%s\n' 'ERROR: build must run inside Docker or Podman; refusing to modify the Termux host' >&2
    return 1
  fi

  if [[ -z "${TERMUX_IMAGE:-}" ]]; then
    printf '%s\n' 'ERROR: TERMUX_IMAGE must identify the pinned build container' >&2
    return 1
  fi

  if [[ "$TERMUX_IMAGE" != "$expected_image_ref" ]]; then
    printf 'ERROR: TERMUX_IMAGE mismatch: expected %s, got %s\n' "$expected_image_ref" "$TERMUX_IMAGE" >&2
    return 1
  fi
}
