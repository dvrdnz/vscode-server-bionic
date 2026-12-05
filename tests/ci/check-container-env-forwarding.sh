#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
WORKFLOW="$ROOT/.github/workflows/ci.yml"
PROVENANCE="$ROOT/ci/source-provenance.sh"
TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# The pinned image runs /entrypoint.sh, which starts every command through
# "su -s env system -- -i ...". The "env -i" empties the environment and the
# entrypoint restores exactly the variables listed below. Every other value,
# including every "docker run --env" value, is invisible inside the container.
ALLOWED_ENV=(ANDROID_DATA ANDROID_ROOT HOME LANG PATH PREFIX TMPDIR TZ TERM)

# Extract the standalone addon login-shell program and the two independent
# full-assembly programs. The standalone build is intentionally a third,
# separate container invocation; only the two full assemblies must be equal.
mapfile -t start_lines < <(grep -n "bash -lc '" "$WORKFLOW" | cut -d: -f1)
mapfile -t end_lines < <(grep -nE "^[[:space:]]*'[[:space:]]+_[[:space:]]" "$WORKFLOW" | cut -d: -f1)
[[ "${#start_lines[@]}" -eq 3 && "${#end_lines[@]}" -eq 3 ]] || fail 'expected one standalone addon build and two full assembly programs in the workflow'
for index in 0 1 2; do
  [[ "${start_lines[$index]}" -lt "${end_lines[$index]}" ]] || fail "malformed container build program $index in the workflow"
  sed -n "$(( start_lines[$index] + 1 )),$(( end_lines[$index] - 1 ))p" "$WORKFLOW" > "$TMP/inner-$index.sh"
  if grep -Fq "'" "$TMP/inner-$index.sh"; then
    fail "container build program $index contains a single quote and cannot be parsed unambiguously"
  fi
done
grep -Fq 'bash /workspace/ci/build-termux-native-addons.sh' "$TMP/inner-0.sh" || fail 'the first container program does not run the standalone addon builder'
grep -Fq 'export TERMUX_IMAGE SOURCE_DATE_EPOCH' "$TMP/inner-0.sh" || fail 'the standalone builder does not receive its pinned image and source timestamp'
grep -Fq 'export PREFIX="$TERMUX_PREFIX" HOME="$TERMUX_HOME" TMPDIR="$TERMUX_TMP"' "$TMP/inner-0.sh" || fail 'the standalone builder does not restore its Termux paths'
cmp --silent "$TMP/inner-1.sh" "$TMP/inner-2.sh" || fail 'the two full assembly container programs differ'

# The stub replaces the real assembly so that the test can observe which
# environment variables actually reach the build.
cat > "$TMP/stub-assembly.sh" <<STUB
#!/usr/bin/env bash
set -Eeuo pipefail
env | sort > "$TMP/reached.env"
STUB
sed -e "s#/data/data/com.termux/files/usr/tmp/work#$TMP/work#g" \
    -e "s#/workspace/ci/assemble-termux-runtime.sh#$TMP/stub-assembly.sh#g" \
    "$TMP/inner-1.sh" > "$TMP/inner-sandbox.sh"
grep -Fq "$TMP/stub-assembly.sh" "$TMP/inner-sandbox.sh" || fail 'the stub assembly was not injected into the build program'

IMAGE='termux/termux-docker:aarch64@sha256:45aedb5a8c0a69fb21d43132c79e6ae4bcd9b4d857213453e98825878cc47d9a'
EPOCH='1795910400'
COMMIT='0123456789abcdef0123456789abcdef01234567'
RELEASE='1.149.0'

# Negative control: under the container allow-list the source identity is not
# present, so a build that depends on the environment alone cannot start.
mkdir -p "$TMP/no-git" "$TMP/home"
BASH_ABS="$(command -v bash)"
if env -i PATH="$TMP/no-git" HOME="$TMP/home" \
     "$BASH_ABS" -c 'source "$1"; vscode_bionic_resolve_source_commit "$2"' _ "$PROVENANCE" "$ROOT" \
     > "$TMP/provenance.out" 2>&1; then
  fail 'the source identity was resolved without a verified source commit'
fi
grep -Fq 'Git is unavailable and no verified BIONIC_SOURCE_COMMIT was supplied' "$TMP/provenance.out" \
  || fail 'the provenance resolver did not report the missing source identity'

# Positive control: the build program receives the inputs as positional
# arguments and re-exports them, exactly like the workflow does.
env -i \
  ANDROID_DATA=/data \
  ANDROID_ROOT=/system \
  HOME="$TMP/home" \
  LANG=en_US.UTF-8 \
  PATH="$(dirname -- "$BASH_ABS"):/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
  PREFIX=/data/data/com.termux/files/usr \
  TMPDIR="$TMP" \
  TZ=UTC \
  TERM=xterm \
  "$BASH_ABS" -lc "$(cat "$TMP/inner-sandbox.sh")" _ "$IMAGE" "$EPOCH" "$COMMIT" true "$RELEASE" \
  > "$TMP/run.out" 2>&1 || fail 'the container build program did not run successfully'
[[ -f "$TMP/reached.env" ]] || fail 'the build program did not reach the assembly'
grep -Fxq "TERMUX_IMAGE=$IMAGE" "$TMP/reached.env" || fail 'TERMUX_IMAGE did not reach the build'
grep -Fxq "SOURCE_DATE_EPOCH=$EPOCH" "$TMP/reached.env" || fail 'SOURCE_DATE_EPOCH did not reach the build'
grep -Fxq "BIONIC_SOURCE_COMMIT=$COMMIT" "$TMP/reached.env" || fail 'BIONIC_SOURCE_COMMIT did not reach the build'
grep -Fxq 'BIONIC_SOURCE_WORKTREE_CLEAN=true' "$TMP/reached.env" || fail 'BIONIC_SOURCE_WORKTREE_CLEAN did not reach the build'
grep -Fxq "SERVER_RELEASE_VERSION=$RELEASE" "$TMP/reached.env" || fail 'SERVER_RELEASE_VERSION did not reach the build'

printf '%s\n' 'PASS: container build inputs survive the container entrypoint environment'
