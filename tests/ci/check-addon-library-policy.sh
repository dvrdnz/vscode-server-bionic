#!/usr/bin/env bash
set -Eeuo pipefail

# Regression test for the native addon library resolution policy.
#
# Evidence for the rules encoded in ci/addon-library-policy.sh:
#
#  * The pinned Termux nodejs-lts package (nodejs-lts 24.22.3) ships
#    usr/include/node/config.gypi with "OS": "android" and Node's own
#    usr/include/node/common.gypi contains
#
#      ['OS=="android"', { 'target_conditions': [
#          ['_toolset=="target"', { 'libraries': [ '-llog' ] }] ] }]
#
#    so every addon built with node-gyp records liblog.so as a dynamic
#    dependency.
#
#  * The live Termux index offers no liblog package (liblog4c, liblog4c-static
#    and liblog4cxx only) and the Termux prefix contains no liblog.so. The
#    aosp-libs package installs the platform library at
#    $PREFIX/opt/aosp/lib64/liblog.so, and the pinned container symlinks
#    /system to that tree, so the platform library directory is /system/lib64
#    in the container and on the device.
#
#  * The Termux prefix ships neither libc.so, libm.so nor libdl.so. Termux
#    binaries such as bash carry a runpath of $PREFIX/lib and resolve the core
#    libraries from /system/lib64.
#
# The rule that failed in the build rejected every dependency that was not a
# file in the Termux prefix, except for three hardcoded names, and aborted
# with "kerberos addon requires a library the Termux prefix does not provide:
# liblog.so".

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
POLICY="$ROOT/ci/addon-library-policy.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

failures=0
failed() { printf 'ERROR: %s\n' "$*" >&2; failures=$((failures + 1)); }

[[ -f "$POLICY" ]] || { printf 'ERROR: the addon library policy is missing: %s\n' "$POLICY" >&2; exit 1; }

PREFIX_LIB="$TMP/prefix/lib"
PLATFORM_LIB="$TMP/platform/lib64"
mkdir -p "$PREFIX_LIB" "$PLATFORM_LIB"
# A shared object the Termux prefix provides, for example the pinned krb5
# package, and a platform library the device provides.
: > "$PREFIX_LIB/libgssapi_krb5.so.2"
: > "$PLATFORM_LIB/liblog.so"

origin_of() {
  local library="$1" prefix_dir="$2" platform_dir="$3" status=0 output
  output="$(bash -c 'source "$1"; shift; bionic_library_origin "$@"' _ "$POLICY" "$library" "$prefix_dir" "$platform_dir")" || status=$?
  printf '%s' "$output"
  return "$status"
}

check_origin() {
  local description="$1" expected_status="$2" expected_origin="$3" library="$4" status=0 actual
  actual="$(origin_of "$library" "$PREFIX_LIB" "$PLATFORM_LIB")" || status=$?
  if [[ "$status" != "$expected_status" ]]; then
    failed "$description: expected exit status $expected_status, got $status"
    return 1
  fi
  if [[ "$expected_status" -eq 0 && "$actual" != "$expected_origin" ]]; then
    failed "$description: expected origin '$expected_origin', got '$actual'"
    return 1
  fi
  printf 'PASS: %s\n' "$description"
}

# The dynamic dependency list is read from "readelf -d" and contains one
# entry per line. A lookup that expects space separated entries does not find
# the library and rejects a correctly linked addon.
needed_of() {
  local library="$1" needed="$2"
  bash -c 'source "$1"; shift; bionic_library_is_needed "$@"' _ "$POLICY" "$library" "$needed"
}

# The dependency list of the addon that the CI build of 2026-12-02 produced.
REAL_KERBEROS_NEEDED='libkrb5.so.3
libgssapi_krb5.so.2
liblog.so
libc++_shared.so
libdl.so
libm.so
libc.so'

check_needed() {
  local description="$1" expected_status="$2" library="$3" needed="$4" status=0
  needed_of "$library" "$needed" || status=$?
  if [[ "$status" != "$expected_status" ]]; then
    failed "$description: expected exit status $expected_status, got $status"
    return 1
  fi
  printf 'PASS: %s\n' "$description"
}

check_needed 'a library of a newline separated dependency list is found' 0 'libgssapi_krb5.so.2' "$REAL_KERBEROS_NEEDED"
check_needed 'a library of a space separated dependency list is found' 0 'libgssapi_krb5.so.2' 'libkrb5.so.3 libgssapi_krb5.so.2 liblog.so'
check_needed 'a library that the dependency list does not contain is not found' 1 'libgssapi_krb5.so.3' "$REAL_KERBEROS_NEEDED"
check_needed 'the platform library of the real dependency list is found' 0 'liblog.so' "$REAL_KERBEROS_NEEDED"

# Mutation probe: the previous lookup only understood space separated
# entries and therefore rejected the correctly linked addon. The regression
# test must detect that difference.
space_only_status=0
bash -c 'case " $2 " in *" $1 "*) exit 0;; *) exit 1;; esac' \
  _ 'libgssapi_krb5.so.2' "$REAL_KERBEROS_NEEDED" || space_only_status=$?
if [[ "$space_only_status" -eq 0 ]]; then
  failed 'a space separated lookup finds the library in the real newline separated dependency list; the regression is not detected'
else
  printf 'PASS: a space separated lookup misses the real newline separated dependency list (mutation detected)\n'
fi

check_origin 'the Bionic core library libc.so resolves as a core library' 0 'bionic-core' 'libc.so'
check_origin 'the Bionic core library libm.so resolves as a core library' 0 'bionic-core' 'libm.so'
check_origin 'the Bionic core library libdl.so resolves as a core library' 0 'bionic-core' 'libdl.so'
check_origin 'a shared object of the Termux prefix resolves as a prefix library' 0 'termux-prefix' 'libgssapi_krb5.so.2'
check_origin 'liblog.so resolves as an Android platform library' 0 'android-platform' 'liblog.so'
check_origin 'an unknown library resolves nowhere' 1 '' 'libunknown.so'

# The platform library must exist. A known platform library that is missing
# from the platform directory fails closed with a distinct exit status.
rm -f "$PLATFORM_LIB/liblog.so"
check_origin 'a known platform library that is missing from the platform directory fails closed' 2 '' 'liblog.so'
: > "$PLATFORM_LIB/liblog.so"

# The prefix takes precedence over the platform directory.
: > "$PREFIX_LIB/liblog.so"
check_origin 'a library the prefix provides is classified as a prefix library' 0 'termux-prefix' 'liblog.so'
rm -f "$PREFIX_LIB/liblog.so"

# Mutation probe: without the Android platform list the very defect that broke
# the build must be detected again.
mutation_status=0
bash -c 'source "$1"; ANDROID_PLATFORM_LIBRARIES=""; bionic_library_origin liblog.so "$2" "$3"' \
  _ "$POLICY" "$PREFIX_LIB" "$PLATFORM_LIB" >/dev/null || mutation_status=$?
if [[ "$mutation_status" -eq 0 ]]; then
  failed 'liblog.so still resolves when the Android platform list is empty; the original defect is not detected'
else
  printf 'PASS: the policy rejects liblog.so without the Android platform list (mutation detected)\n'
fi

# The platform library directory is the device directory, with the container
# fallback to the aosp-libs tree.
mkdir -p "$TMP/prefix/opt/aosp/lib64"
system_lib_dir="$(bash -c 'source "$1"; bionic_android_system_lib_dir "$2"' _ "$POLICY" "$TMP/prefix")" || system_lib_dir=''
if [[ -d /system/lib64 ]]; then
  expected_system_lib_dir='/system/lib64'
else
  expected_system_lib_dir="$TMP/prefix/opt/aosp/lib64"
fi
if [[ "$system_lib_dir" == "$expected_system_lib_dir" ]]; then
  printf 'PASS: the Android platform library directory is %s\n' "$system_lib_dir"
else
  failed "the Android platform library directory: expected '$expected_system_lib_dir', got '$system_lib_dir'"
fi

if [[ ! -d /system/lib64 ]]; then
  missing_status=0
  bash -c 'source "$1"; bionic_android_system_lib_dir "$2"' _ "$POLICY" "$TMP/empty-prefix" >/dev/null || missing_status=$?
  if [[ "$missing_status" -eq 0 ]]; then
    failed 'a missing platform library directory is not reported'
  else
    printf 'PASS: a missing platform library directory fails closed\n'
  fi
fi

if (( failures > 0 )); then
  printf '%d\n' "$failures" >&2
  exit 1
fi
printf 'PASS: the native addon library resolution policy classifies Bionic core, Android platform and Termux prefix libraries correctly\n'