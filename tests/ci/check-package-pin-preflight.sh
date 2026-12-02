#!/usr/bin/env bash
set -Eeuo pipefail

# Functional test for the Termux package pin preflight in
# ci/assemble-termux-runtime.sh. The preflight runs before "pkg install" and
# has to fail closed when a pinned package version is no longer the repository
# candidate, so that a stale pin produces a named error instead of an opaque
# package-manager failure halfway through the build.

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
ASSEMBLY="$ROOT/ci/assemble-termux-runtime.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

failures=0
note() { printf '%s\n' "$*"; }
failed() { printf 'ERROR: %s\n' "$*" >&2; failures=$((failures + 1)); }

extract_function() {
  local name="$1"
  awk -v name="$name" '
    $0 == name "() {" { inside = 1 }
    inside { print }
    inside && $0 == "}" { exit }
  ' "$ASSEMBLY"
}

for name in termux_candidate_version require_termux_candidate termux_available_versions require_termux_available; do
  if [[ -z "$(extract_function "$name")" ]]; then
    failed "the assembly script does not define $name()"
  fi
done
(( failures == 0 )) || exit 1

{
  extract_function termux_candidate_version
  extract_function require_termux_candidate
  extract_function termux_available_versions
  extract_function require_termux_available
} > "$TMP/preflight.sh"

if grep -Eq '^[[:space:]]*return[[:space:]]' "$TMP/preflight.sh"; then
  failed 'the extracted preflight helpers must not contain a stray return'
fi

# A stand-in for apt-cache that emulates the Termux repository layout:
# "apt-cache policy" reports the candidate, "apt-cache madison" lists every
# published version. The version table mirrors the pinned Termux index.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/apt-cache" <<'FAKE'
#!/usr/bin/env bash
set -u
command="${1:-}"
package="${2:-}"
table="${FAKE_APT_TABLE:?}"
versions="$(awk -F'|' -v p="$package" '$1 == p { print $2; exit }' "$table")"
case "$command" in
  policy)
    if [[ -z "$versions" ]]; then
      printf 'N: Unable to locate package %s\n' "$package"
      exit 0
    fi
    candidate="${versions%%,*}"
    printf 'Installed: (none)\n'
    printf '  Candidate: %s\n' "$candidate"
    printf '  Version table:\n'
    printf '     %s 500\n' "$candidate"
    printf '        500 https://packages-cf.termux.dev/apt/termux-main Packages\n'
    ;;
  madison)
    [[ -n "$versions" ]] || exit 0
    IFS=',' read -r -a list <<< "$versions"
    for version in "${list[@]}"; do
      # Real apt pads the package name and the version to a fixed width and
      # right-aligns both fields, so a short package name produces leading
      # whitespace and shifts every field.
      printf '%10s | %10s | https://packages-cf.termux.dev/apt/termux-main\n' "$package" "$version"
    done
    ;;
  *)
    exit 1
    ;;
esac
FAKE
chmod +x "$TMP/bin/apt-cache"

cat > "$TMP/table" <<'TABLE'
nodejs-lts|24.22.3
libicu|79.1
npm|12.2.3
krb5|1.22.3
rust-std-aarch64-linux-android|1.100.1,1.100.0-1
getconf|0.6-1,0.5-1
TABLE

make_runner() {
  local code="$1" path="$2"
  {
    printf '%s\n' '#!/usr/bin/env bash'
    printf '%s\n' 'set -Eeuo pipefail'
    printf '%s\n' 'fail() { printf "PREFLIGHT: %s\n" "$*"; exit 42; }'
    printf 'source %q\n' "$TMP/preflight.sh"
    printf '%s\n' "$code"
  } > "$path"
}

expect_status() {
  local description="$1" expected="$2" code="$3" status=0 output=''
  make_runner "$code" "$TMP/case.sh"
  output="$(PATH="$TMP/bin:$PATH" FAKE_APT_TABLE="$TMP/table" bash "$TMP/case.sh" 2>&1)" || status=$?
  if [[ "$status" != "$expected" ]]; then
    failed "$description: expected exit $expected, got $status (output: $output)"
    return 1
  fi
  note "PASS: $description"
  printf '%s' "$output" > "$TMP/last-output"
  return 0
}

expect_output() {
  local needle="$1"
  if ! grep -Fq -- "$needle" "$TMP/last-output"; then
    failed "the preflight message does not name the expected text: $needle"
    return 1
  fi
  return 0
}

expect_status 'a current candidate pin is accepted' 0 \
  'require_termux_candidate nodejs-lts 24.22.3'
expect_status 'a stale candidate pin is rejected' 42 \
  'require_termux_candidate nodejs-lts 24.99.0'
expect_output 'available: 24.22.3'
expect_output 'update the pin in ci/toolchain.lock.json'

expect_status 'the pinned Rust standard library is accepted' 0 \
  'require_termux_candidate rust-std-aarch64-linux-android 1.100.1'
expect_status 'a published but not installed version is available' 0 \
  'require_termux_available rust-std-aarch64-linux-android 1.100.0-1'
expect_status 'an unpublished version is rejected' 42 \
  'require_termux_available rust-std-aarch64-linux-android 1.100.0'
expect_output 'not installable from the pinned repository'
expect_output 'candidate: 1.100.1'

# The madison output is padded to a fixed width. A package name shorter than
# that width is right-aligned and therefore produces leading whitespace, which
# shifts every field. Reading a fixed field index therefore returns the package
# name instead of the version, and the availability check fails for exactly the
# short package names.
padded_line="$(printf '%10s | %10s | %s\n' getconf 0.6-1 'https://packages-cf.termux.dev/apt/termux-main')"
legacy_field="$(printf '%s\n' "$padded_line" | awk -F'[|[:space:]]+' '{print $2}')"
if [[ "$legacy_field" == "0.6-1" ]]; then
  failed 'the legacy field extraction unexpectedly yields the version for a short package name'
else
  printf 'PASS: the legacy field extraction yields '$legacy_field' instead of the version\n'
fi
fixed_field="$(printf '%s\n' "$padded_line" | awk -F'|' '{ version=$2; gsub(/[[:space:]]/, "", version); if (version != "") print version }')"
if [[ "$fixed_field" != "0.6-1" ]]; then
  failed 'the pipe-based extraction does not yield the version for a short package name'
else
  printf 'PASS: the pipe-based extraction yields the version for a short package name\n'
fi

expect_status 'the pinned getconf version is available' 0 \
  'require_termux_available getconf 0.6-1'
expect_status 'an older published version of a short package name is available' 0 \
  'require_termux_available getconf 0.5-1'
expect_status 'an unpublished version of a short package name is rejected' 42 \
  'require_termux_available getconf 0.9-9'
expect_status 'an unknown package has no candidate' 42 \
  'require_termux_candidate no-such-package 1.0'
expect_output 'available: none'

# The assembly script must apply the preflight to every pinned package.
for package in nodejs-lts libicu npm krb5; do
  grep -Fq "require_termux_candidate $package " "$ASSEMBLY" || \
    failed "the assembly script does not check the candidate of $package"
done
grep -Fq 'require_termux_available rust-std-aarch64-linux-android' "$ASSEMBLY" || \
  failed 'the assembly script does not check the Rust standard library version'
grep -Fq 'require_termux_available getconf' "$ASSEMBLY" || \
  failed 'the assembly script does not check the getconf version'

if (( failures > 0 )); then
  printf 'FAIL: %d package pin preflight check(s) failed\n' "$failures" >&2
  exit 1
fi
printf '%s\n' 'PASS: the Termux package pin preflight accepts current pins and rejects stale pins'
