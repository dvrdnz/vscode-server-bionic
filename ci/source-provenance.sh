#!/usr/bin/env bash
set -Eeuo pipefail

# Resolve the source identity without requiring Git inside the Termux bootstrap.
# CI supplies the commit and a host-verified clean-worktree assertion. Local
# builds may omit both values and resolve them from a real clean Git checkout.
vscode_bionic_resolve_source_commit() {
  local root="$1"
  local commit="${BIONIC_SOURCE_COMMIT:-}"

  if [[ -n "$commit" ]]; then
    [[ "$commit" =~ ^[0-9a-fA-F]{40}$ ]] || {
      printf '%s\n' 'ERROR: BIONIC_SOURCE_COMMIT must be a full 40-character Git commit SHA' >&2
      return 1
    }
    [[ "${BIONIC_SOURCE_WORKTREE_CLEAN:-}" == true ]] || {
      printf '%s\n' 'ERROR: externally supplied source identity requires BIONIC_SOURCE_WORKTREE_CLEAN=true' >&2
      return 1
    }
    printf '%s\n' "${commit,,}"
    return 0
  fi

  command -v git >/dev/null 2>&1 || {
    printf '%s\n' 'ERROR: Git is unavailable and no verified BIONIC_SOURCE_COMMIT was supplied' >&2
    return 1
  }
  git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1 || {
    printf '%s\n' 'ERROR: assembly requires a Git checkout or verified source identity' >&2
    return 1
  }
  local status
  status="$(git -C "$root" status --porcelain --untracked-files=all)" || {
    printf '%s\n' 'ERROR: cannot inspect source Git worktree state' >&2
    return 1
  }
  [[ -z "$status" ]] || {
    printf '%s\n' 'ERROR: source Git worktree must be clean; commit intended source changes before building' >&2
    return 1
  }
  git -C "$root" rev-parse HEAD
}
