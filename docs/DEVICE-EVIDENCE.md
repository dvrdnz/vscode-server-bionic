# Device evidence protocol

This document defines how the device-side release gates are closed. It is the
only path to `release_ready: true`: every gate in
`runtime/manifest/native-artifacts.json` must be backed by an observation
made on the real target, not by a source-level test and not by a report from
an earlier build.

## Evidence rule

A gate is closed only when all of the following hold:

- The observation was made with the package that is being released, identified
  by its version and SHA-256.
- The observation was made on the declared target (Poco X7 Pro, Android,
  Termux AArch64).
- The output that proves the claim is recorded verbatim, with the command
  that produced it.
- The claim does not depend on a component that the release payload removes.

Anything else is an observation, not evidence. A failing or partial observation
keeps its gate false.

## Preconditions

| Item | Value |
|---|---|
| Package | `vscode-server-bionic`, `Architecture: aarch64` |
| Candidate package | `vscode-server-bionic_1.148.0-1~bootstrap_aarch64.deb` |
| Upgrade-test package | `vscode-server-bionic_1.148.0-1~bootstrap2_aarch64.deb` |
| Server commit | `661626d0e72f97806550790a98fb87116c9db825` |
| Server version | `1.148.0` |
| Termux prefix | `/data/data/com.termux/files/usr` |
| Package root | `$PREFIX/lib/vscode-server-bionic` |
| Server tree | `$PKGROOT/.vscode-server/bin/661626d0e72f97806550790a98fb87116c9db825` |
| Bundled Node | `$PKGROOT/runtime/bin/node`, `v24.22.3` |
| Launcher | `$PREFIX/bin/code-server-bionic` |
| Device dependencies | `libc++ openssl c-ares libsqlite zlib krb5 getconf` |

The `.deb` must come from a green CI run of the candidate commit. Its digest
is published with the run and must be recorded before any test below runs.

Set these once per session:

```sh
export PREFIX=/data/data/com.termux/files/usr
export PKGROOT="$PREFIX/lib/vscode-server-bionic"
export COMMIT=661626d0e72f97806550790a98fb87116c9db825
export SERVER="$PKGROOT/.vscode-server/bin/$COMMIT"
export NODE="$PKGROOT/runtime/bin/node"
export EVIDENCE="$HOME/vscode-bionic-evidence"
mkdir -p "$EVIDENCE"
```

Capture the device identity once:

```sh
{
  echo "date=$(date -Is)"
  echo "android_sdk=$(getprop ro.build.version.sdk)"
  echo "android_release=$(getprop ro.build.version.release)"
  echo "device=$(getprop ro.product.model)"
  echo "abi=$(getprop ro.product.cpu.abi)"
  echo "termux=$(pkg show termux 2>/dev/null | sed -n 's/^Version: //p')"
  echo "uname=$(uname -a)"
} | tee "$EVIDENCE/00-device.txt"
```

## Gate map

| Gate | Procedure |
|---|---|
| `termux_device_package_install_remove` | V1 |
| `runtime_smoke_device_validation` | V2 |
| `remote_ssh_device_validation` | V3 |
| `remote_bootstrap_getconf_verified` | V3 |
| `kerberos_negotiate_challenge` | V4 |
| `large_workspace_watcher_verified` | V5 |
| `icu_compatibility_warning_resolved` | V6 |
| `kept_native_abi_verified` | V7 |
| `pty_lifecycle_device_verified` | V8 |
| `extension_installation_device_verified` | V9 |
| `package_upgrade_rollback_device_verified` | V10 |
| `native_addon_output_hashes_pinned` | V11 |

## V1 — package install and removal

Covers `termux_device_package_install_remove`.

```sh
cd "$EVIDENCE"
cp /sdcard/Download/vscode-server-bionic_*_aarch64.deb .
sha256sum vscode-server-bionic_*_aarch64.deb | tee 01-package.sha256
dpkg-deb --info vscode-server-bionic_*_aarch64.deb | tee 02-package-info.txt

mkdir -p "$HOME/.vscode-server"
printf 'user-state-before-install\n' > "$HOME/.vscode-server/bionic-preserve-sentinel"

pkg install ./vscode-server-bionic_*_aarch64.deb 2>&1 | tee 03-install.log
grep -q 'vscode-server-bionic installed.' 03-install.log && echo INSTALL_POSTINST_OK
grep -q 'Existing ~/.vscode-server was not modified.' 03-install.log && echo USER_STATE_UNTOUCHED

dpkg -s vscode-server-bionic | grep -E '^(Package|Version|Architecture|Status):' | tee 04-dpkg-status.txt
test -x "$PREFIX/bin/code-server-bionic" && echo LAUNCHER_OK
test -x "$SERVER/node" && echo SERVER_LAUNCHER_OK
test -f "$SERVER/out/server-main.js" && echo SERVER_PAYLOAD_OK
test -f "$HOME/.vscode-server/bionic-preserve-sentinel" && echo USER_STATE_PRESERVED_AFTER_INSTALL

pkg uninstall vscode-server-bionic 2>&1 | tee 05-remove.log
test ! -e "$SERVER" && echo PACKAGE_TREE_REMOVED
test ! -e "$PREFIX/bin/code-server-bionic" && echo LAUNCHER_REMOVED
test -f "$HOME/.vscode-server/bionic-preserve-sentinel" && echo USER_STATE_PRESERVED_AFTER_REMOVE
```

## V2 — runtime smoke with the real addon set

Covers `runtime_smoke_device_validation`. Use the repository test, not an
inline reimplementation, so that the device runs the same assertions as CI.

```sh
cd "$EVIDENCE"
curl -fL "https://raw.githubusercontent.com/dvrdnz/vscode-server-bionic/<candidate-commit>/ci/smoke-addons.cjs" -o smoke-addons.cjs
sha256sum smoke-addons.cjs | tee 06-smoke-script.sha256

cd "$SERVER"
"$NODE" "$EVIDENCE/smoke-addons.cjs" 2>&1 | tee "$EVIDENCE/07-addon-smoke.log"
```

The run must reach the end without an assertion error. It loads
`node-pty`, `@parcel/watcher`, `@vscode/native-watchdog`, `@vscode/sqlite3`,
`@vscode/spdlog`, `vsda` and `kerberos`, runs a SQLite query, validates a
`vsda` signature and subscribes to the native watcher.

A load failure is the primary device signal for the liblog, GSS and
source-patch regressions: record the exact `dlopen failed` or
`cannot locate symbol` line.

## V3 — Remote-SSH and bootstrap

Covers `remote_ssh_device_validation` and `remote_bootstrap_getconf_verified`.

Reinstall the package (`pkg install`), then connect with the Remote-SSH
client. Use the configuration that already works on this device; the client
side must not be changed for the release candidate. Record:

- the client-side Remote-SSH output log of the connection, including the
  exact command line that starts the server,
- the exit status of that remote command,
- the terminal behaviour.

The packaged server tree carries the upstream entry point
`$SERVER/bin/code-server`, which runs `$SERVER/node $SERVER/out/server-main.js`.
The packaged launcher `$PREFIX/bin/code-server-bionic` does the same. Whichever
entry point the client uses, the recorded log must show the start of commit
`661626d0e72f97806550790a98fb87116c9db825`.

On the device:

```sh
{
  echo "getconf_LONG_BIT=$(getconf LONG_BIT)"
  echo "getconf_LONG_BIT_exit=$?"
  echo "getconf_path=$(command -v getconf)"
} | tee "$EVIDENCE/08-getconf.txt"
```

`getconf LONG_BIT` must print `64`. The package `postinst` already refuses
an installation whose `getconf LONG_BIT` is not `64`, so a successful
installation is the first half of the proof; the recorded output is the
second half.

The Remote-SSH server log must contain the server start of commit
`661626d0e72f97806550790a98fb87116c9db825` and no loader error for the
bundled addons.

## V4 — Kerberos Negotiate challenge

Covers `kerberos_negotiate_challenge`.

The addon must complete a real GSSAPI exchange against a KDC. This gate
cannot be closed without a reachable realm.

```sh
export KRB5_CONFIG="$PREFIX/etc/krb5.conf"   # or a realm-specific file
cat "$EVIDENCE/09-krb5.conf"                  # the exact realm configuration used
cd "$SERVER"
"$NODE" "$EVIDENCE/10-negotiate.cjs" 2>&1 | tee "$EVIDENCE/11-negotiate.log"
```

`10-negotiate.cjs` must call `kerberos.initializeClient(service, options,
cb)`, perform `client.step()` and write the resulting SPNEGO token. Record
the token length and the server response. A DNS or `KDC_ERR_PREAUTH_FAILED`
error means the realm was not reached: the gate stays false.

## V5 — large workspace watcher

Covers `large_workspace_watcher_verified`.

```sh
mkdir -p "$HOME/bigws"
cd "$HOME/bigws"
for i in $(seq 1 200); do
  mkdir -p "d$i"
  for j in $(seq 1 500); do : > "d$i/f$j.txt"; done
done
cat /proc/sys/fs/inotify/max_user_watches | tee "$EVIDENCE/12-inotify-limit.txt"
find . -type f | wc -l
```

Open that workspace in the Remote-SSH session and change files in it. The
server log must show the native watcher exhausting the inotify capacity and
switching to the polling fallback:

```
[Bionic] native file watcher exhausted inotify capacity; using recursive fs polling (interval=1000ms) for this subscription: <dir>
```

`grep` the server log for that line and record it. File changes in the large
workspace must still be observed; the fallback is slower but must not lose
events.

## V6 — ICU warning

Covers `icu_compatibility_warning_resolved`.

The warning `bionic-icu: couldn't find u_hasBinaryProperty_60` is emitted by
the Android C library, not by this package. AOSP `libc/bionic/icu.cpp`
implements `__find_icu_symbol()`:

```c
void* __find_icu_symbol(const char* symbol_name) {
  static bool found_icu = __find_icu();
  if (!found_icu) return nullptr;
  void* symbol = dlsym(g_libicu_handle, symbol_name);
  if (symbol == nullptr) {
    async_safe_format_log(ANDROID_LOG_ERROR, "bionic-icu", "couldn't find %s", symbol_name);
  }
  return symbol;
}
```

The message goes to the Android log with the tag `bionic-icu`. Android has
no public `libicu.so`, so the lookup always fails on the affected releases.
The symbol name carries the `_60` suffix because Android renames the ICU
entry points per platform version. When the symbol is missing, the affected
libc function falls back to its narrow path, so the effect is a log entry and
no functional loss.

The gate is closed by proving that the release candidate does not produce the
message itself and that the message, where it appears, comes from the
platform:

```sh
logcat -d -s bionic-icu > "$EVIDENCE/13-logcat-bionic-icu.txt" 2>&1
grep -c 'bionic-icu' "$EVIDENCE/13-logcat-bionic-icu.txt"
# The server's own output must not contain the message:
grep -c 'bionic-icu' "$EVIDENCE"/07-addon-smoke.log
```

Also confirm that the payload carries no ICU-60 reference of its own. The CI
artifact `icu-symbol-report.txt` records that result for the same commit;
compare it with the device finding.

## V7 — kept native tools

Covers `kept_native_abi_verified`.

Three upstream AArch64 tools are kept because they are statically linked and
need no C library: the `rg` of the server, the Copilot SDK `rg` and
`tgrep`. They must execute on the device.

```sh
cd "$SERVER"
for tool in \
  node_modules/@vscode/ripgrep-universal/bin/linux-arm64/rg \
  node_modules/@microsoft/copilot-sdk-linux-arm64/ripgrep/bin/linux-arm64/rg \
  node_modules/@microsoft/copilot-sdk-linux-arm64/tgrep/bin/linux-arm64/tgrep
do
  "$tool" --version && echo "TOOL_OK $tool"
done 2>&1 | tee "$EVIDENCE/14-kept-tools.txt"
```

Every listed tool must print its version. A missing loader or `libc.so`
error contradicts the static classification and keeps the gate false.

## V8 — PTY lifecycle

Covers `pty_lifecycle_device_verified`.

In the Remote-SSH terminal of V3, run in this order and record the outcome of
each step:

1. Open a terminal and run `printf 'hello\n'` — output must appear.
2. Resize the terminal — the shell must redraw at the new width.
3. Send `SIGINT` (Ctrl+C) to a running command — the command must stop.
4. Close the terminal and open a new one — the new terminal must start
   cleanly.
5. Reconnect the Remote-SSH session — the terminal must work again.

Record each step with its result. `Platform not supported`,
`unknown ptyHost/* channel` or a `createProcess` timeout is a failure.

## V9 — extension installation

Covers `extension_installation_device_verified`.

The Bionic profile removes `@vscode/vsce-sign` and forces the local
verification flag to `false` in `out/server-main.js`, so an unsigned VSIX
must install.

The upstream CLI entry point `$SERVER/bin/remote-cli/code` runs
`$SERVER/out/server-cli.js`, which implements `--install-extension`,
`--uninstall-extension` and `--update-extensions`.

```sh
cd "$SERVER"
ls extensions | head
"$SERVER/bin/remote-cli/code" --install-extension /path/to/unsigned.vsix 2>&1 | tee "$EVIDENCE/15-extension-install.log"
```

The installation must succeed. A signature or publisher-certificate error
means the server-side signature policy is not in effect and the gate stays
false.

## V10 — upgrade and rollback

Covers `package_upgrade_rollback_device_verified`.

```sh
# The CI run ships two installable bootstrap packages: the candidate and the
# upgrade-test package. The second one sorts above the candidate and below the
# release version.
ls -l vscode-server-bionic_1.148.0-1~bootstrap_aarch64.deb \
      vscode-server-bionic_1.148.0-1~bootstrap2_aarch64.deb

# Install the candidate first.
pkg install ./vscode-server-bionic_1.148.0-1~bootstrap_aarch64.deb 2>&1 | tee 16-upgrade-from.log
dpkg -s vscode-server-bionic | grep -E '^Version:'

# Upgrade to the second version.
pkg install ./vscode-server-bionic_1.148.0-1~bootstrap2_aarch64.deb 2>&1 | tee 17-upgrade-to.log
dpkg -s vscode-server-bionic | grep -E '^Version:'

# Roll back to the candidate.
pkg install ./vscode-server-bionic_1.148.0-1~bootstrap_aarch64.deb 2>&1 | tee 18-rollback.log
dpkg -s vscode-server-bionic | grep -E '^Version:'

# The version order must hold.
dpkg --compare-versions '1.148.0-1~bootstrap' lt '1.148.0-1~bootstrap2' && echo ORDER_CANDIDATE_LT_UPGRADE
dpkg --compare-versions '1.148.0-1~bootstrap2' lt '1.148.0-1' && echo ORDER_UPGRADE_LT_RELEASE
```

The upgrade must not remove the package data directory, and the rollback
must restore the previous version. The release version `1.148.0-1` sorts above
both bootstrap versions, so the later release upgrade is a normal upgrade and
not a downgrade.

## V11 — pinning the addon output hashes

Covers `native_addon_output_hashes_pinned).

The hashes are not guessed. They are read from the artifact of the release
build, and the release build then verifies them.

```sh
cat "$EVIDENCE/20-addon-output-hashes.json"
```

The file lists one SHA-256 per addon:
`node-pty`, `@parcel/watcher`, `@vscode/native-watchdog`,
`@vscode/sqlite3`, `@vscode/spdlog`, `vsda` and `kerberos`.

Copy these values into `runtime/manifest/addons.json` as the `sha256` field
of each addon and set `status` to `output-hash-pinned`. The values are also
recorded under BIONIC-013 in `REGRESSION-TRACKER.md`.

Verify the copy on the device as well:

```sh
cd "$SERVER"
# Compare the installed addons with the artifact values:
for f in node_modules/node-pty/build/Release/pty.node \
         node_modules/@parcel/watcher/build/Release/watcher.node \
         node_modules/@vscode/native-watchdog/build/Release/watchdog.node \
         node_modules/@vscode/sqlite3/build/Release/vscode-sqlite3.node \
         node_modules/@vscode/spdlog/build/Release/spdlog.node \
         node_modules/vsda/build/Release/vsda.node \
         node_modules/kerberos/build/Release/kerberos.node; do
  sha256sum "$f"
done | tee "$EVIDENCE/21-installed-addon-hashes.txt"
```

The installed digests must equal the digests in `addon-output-hashes.json`.

## Final flip

The release candidate is only valid when the following hold simultaneously,
because the release hash mode requires `release_ready` and `release_ready`
requires the pinned hashes:

1. All eleven device gates have recorded evidence. The upgrade and
   rollback gate uses the two bootstrap packages, so its evidence exists
   before the release build and does not depend on it.
2. `runtime/manifest/addons.json` carries the seven pinned hashes.
3. `runtime/manifest/native-artifacts.json` sets all fifteen
   `required_evidence` flags to `true` and `release_ready` to `true`.
4. `tools/validate_manifests.py` accepts the manifests.

A release build then runs in `release` hash mode: `ci/verify-addon-hashes.py`
compares every staged addon with its pin and fails the build on a mismatch,
and `ci/native-artifact-policy.py` refuses the run unless
`release_ready` is true.

## Evidence record

One record per gate. Keep it with the release notes.

```
gate: large_workspace_watcher_verified
package: vscode-server-bionic_1.148.0-1~bootstrap_aarch64.deb
package_sha256: <sha256>
commit: 9804e0b
device: <model> / Android <release> (SDK <sdk>) / Termux <version>
command: <the exact command that produced the evidence>
output:
<verbatim output>
observed: <what the output proves>
```
