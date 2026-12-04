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

A gate may also be closed over a byte-identical payload. When the observation
was made with a package whose runtime and native addons are byte-identical to
the ones in the release package, the observation carries over to the release
package. Such a gate is recorded as TRANSFERRED and never as a fresh
observation. The proof is a digest comparison of every file of the runtime and
of the native addons against the pinned values, plus the ownership of every
file through `dpkg -L`. `collect-device-evidence.sh` writes that proof to
`13-payload-identity.txt` and accepts a transfer only when that file ends with
`PAYLOAD_IDENTITY_OK`.

## Preconditions

| Item | Value |
|---|---|
| Package | `vscode-server-bionic`, `Architecture: aarch64` |
| Candidate package | `vscode-server-bionic_1.148.0-1~bootstrap_aarch64.deb` for the bootstrap run, `vscode-server-bionic_1.148.0-1_aarch64.deb` for the release run |
| Upgrade-test package | `vscode-server-bionic_1.148.0-1~bootstrap2_aarch64.deb` |
| Server commit | `661626d0e72f97806550790a98fb87116c9db825` |
| Server version | `1.148.0` |
| Termux prefix | `/data/data/com.termux/files/usr` |
| Package root | `$PREFIX/lib/vscode-server-bionic` |
| Server tree | `$PKGROOT/.vscode-server/bin/661626d0e72f97806550790a98fb87116c9db825` |
| Server log | `$PKGROOT/.vscode-server/.661626d0e72f97806550790a98fb87116c9db825.log` |
| User extensions | `$PKGROOT/.vscode-server/extensions` |
| Bundled Node | `$PKGROOT/runtime/bin/node`, `v24.22.3` |
| Launcher | `$PREFIX/bin/code-server-bionic` |
| Device dependencies | `libc++ openssl c-ares libsqlite zlib krb5 getconf` |

The `.deb` must come from a green CI run of the candidate commit. Its digest
is published with the run and must be recorded before any test below runs.

Set these once per session:

```
sh
export PREFIX=/data/data/com.termux/files/usr
export PKGROOT="$PREFIX/lib/vscode-server-bionic"
export COMMIT=661626d0e72f97806550790a98fb87116c9db825
export SERVER="$PKGROOT/.vscode-server/bin/$COMMIT"
export SERVERLOG="$PKGROOT/.vscode-server/.$COMMIT.log"
export EVIDENCE="$HOME/vscode-bionic-evidence"
mkdir -p "$EVIDENCE"
```

Capture the device identity once:

```
sh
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

## The client configuration

The Remote-SSH client must find the packaged server. The setting is a map
from the SSH host to the directory that holds the server:

```
json
{
  "remote.SSH.serverInstallPath": {
    "your-termux-host-alias": "/data/data/com.termux/files/usr/lib/vscode-server-bionic"
  }
}
```

The client derives the rest of the layout itself. Its generated install
script sets

```
sh
VSCODE_AGENT_FOLDER="<serverInstallPath>/.vscode-server"
VSCH_DIR="$VSCODE_AGENT_FOLDER/bin/$COMMIT_ID"
VSCH_SERVER_SCRIPT="$VSCH_DIR/bin/$SERVER_APP_NAME"
VSCH_LOGFILE="$VSCODE_AGENT_FOLDER/.$COMMIT_ID.log"
```

and starts the server with
`"$VSCH_SERVER_SCRIPT" --start-server --server-data-dir "$VSCODE_AGENT_FOLDER"`,
redirecting its output into `VSCH_LOGFILE`. Two consequences matter for the
procedure:

- The packaged entry point `$SERVER/bin/code-server` is the one that runs. It
  starts `$SERVER/node`, which is the packaged launcher, not the Node binary.
  The launcher sets `NODE_OPTIONS` with the Bionic platform shim and the
  watcher fallback, so the fallback is active in the server process.
- The server output, and with it the watcher fallback line, lands in
  `VSCH_LOGFILE`. The client deletes that file before it starts a new server,
  so the log has to be copied out before the next connection.

The client only runs the upstream `bin/helpers/check-requirements.sh` while it
installs a server. Because the package ships the server tree, the client finds
the installation and skips that glibc check. The server tree is therefore a
precondition of a working Remote-SSH session: when the package is removed, the
client no longer finds an installation, downloads the official glibc server
and retries the connection until the package is installed again.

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

## Evidence files

The collector script writes the automated parts with these names. The manual
parts use the names in the last block.

| File | Content |
|---|---|
| `00-device.txt` | device identity |
| `02-package.sha256` | digests of the candidate and the upgrade-test package |
| `04-install.log` | output of `dpkg -i` for the candidate |
| `07-addon-smoke.log` | output of `ci/smoke-addons.cjs` |
| `08-getconf.txt` | `getconf LONG_BIT` |
| `09-v5-watcher-fallback.log` | output of the watcher fallback harness |
| `10-v6-logcat-bionic-icu.txt` | `logcat -d -s bionic-icu` |
| `11-v7-kept-tools.txt` | version output of the three kept tools |
| `12-v11-installed-addon-hashes.txt` | digests of the seven installed addons |
| `14-v10-upgrade-from.log`, `15-v10-upgrade-to.log`, `16-v10-rollback.log`, `17-v10-version-order.txt` | upgrade and rollback |
| `18-v5-server-log-excerpt.txt` | the fallback line from the server log |
| `19-v1-remove.log` | output of `dpkg -r` |
| `20-evidence-index.txt` | index of the evidence directory |
| `30-v4-kdc-create.log`, `31-v4-kadmin-principal.log`, `32-v4-kdc.log`, `33-v4-kinit.log`, `34-v4-negotiate.log` | Kerberos realm setup and handshake |
| `40-v3-remote-ssh.log` | **manual**: client log of the Remote-SSH connection |
| `41-v8-pty-lifecycle.txt` | **manual**: the five terminal steps and their result |
| `42-v9-extension-install.log` | **manual**: output of the extension installation |
| `44-v9-extension-execution.log` | **manual**: the extension execution observation (activation log line, marker file, package version) |
| `43-v5-server-log.txt` | **manual**: the server log file of the device |

## V1 - package install and removal

Covers `termux_device_package_install_remove`.

```
sh
cd "$EVIDENCE"
cp /sdcard/Download/vscode-server-bionic_*_aarch64.deb .
sha256sum vscode-server-bionic_*_aarch64.deb | tee 01-package.sha256
dpkg-deb --info vscode-server-bionic_*_aarch64.deb | tee 02-package-info.txt

mkdir -p "$HOME/.vscode-server"
printf 'user-state-before-install\n' > "$HOME/.vscode-server/bionic-preserve-sentinel"

dpkg -i ./vscode-server-bionic_*_aarch64.deb 2>&1 | tee 03-install.log
grep -q 'vscode-server-bionic installed.' 03-install.log && echo INSTALL_POSTINST_OK
grep -q 'Existing ~/.vscode-server was not modified.' 03-install.log && echo USER_STATE_UNTOUCHED

dpkg -s vscode-server-bionic | grep -E '^(Package|Version|Architecture|Status):' | tee 04-dpkg-status.txt
test -x "$PREFIX/bin/code-server-bionic" && echo LAUNCHER_OK
test -x "$SERVER/node" && echo SERVER_LAUNCHER_OK
test -f "$SERVER/out/server-main.js" && echo SERVER_PAYLOAD_OK
test -f "$HOME/.vscode-server/bionic-preserve-sentinel" && echo USER_STATE_PRESERVED_AFTER_INSTALL
```

The removal is part of the last phase, because the Remote-SSH session needs
the installed package:

```
sh
dpkg -r vscode-server-bionic 2>&1 | tee 05-remove.log
test ! -e "$SERVER" && echo PACKAGE_TREE_REMOVED
test ! -e "$PREFIX/bin/code-server-bionic" && echo LAUNCHER_REMOVED
test -f "$HOME/.vscode-server/bionic-preserve-sentinel" && echo USER_STATE_PRESERVED_AFTER_REMOVE
```

`dpkg` is used instead of `pkg`, because the Termux wrapper asks for a
confirmation and writes that question into the log file instead of the
terminal.

## V2 - runtime smoke with the real addon set

Covers `runtime_smoke_device_validation`. Use the repository test, not an
inline reimplementation, so that the device runs the same assertions as CI.

```
sh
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

## V3 - Remote-SSH and bootstrap

Covers `remote_ssh_device_validation` and `remote_bootstrap_getconf_verified`.

Connect with the Remote-SSH client using the configuration above. The client
side must not be changed for the release candidate beyond that setting.

Record the client side Remote-SSH output log of the connection as
`40-v3-remote-ssh.log`. It has to contain the line that starts the server,
which names the packaged tree, for example

```
Starting VS Code Server... "/data/data/com.termux/files/usr/lib/vscode-server-bionic/.vscode-server/bin/661626d0e72f97806550790a98fb87116c9db825/bin/code-server" --start-server --server-data-dir "/data/data/com.termux/files/usr/lib/vscode-server-bionic/.vscode-server" ...
```

The same log has to name the server commit `661626d0e72f97806550790a98fb87116c9db825`
and must not contain a loader error for the bundled addons.

On the device:

```
sh
{
  echo "getconf_LONG_BIT=$(getconf LONG_BIT)"
  echo "getconf_LONG_BIT_exit=$?"
  echo "getconf_path=$(command -v getconf)"
} | tee "$EVIDENCE/08-getconf.txt"
```

`getconf LONG_BIT` must print `64`. The package `postinst` already refuses an
installation whose `getconf LONG_BIT` is not `64`, so a successful
installation is the first half of the proof; the recorded output is the
second half.

## V4 - Kerberos Negotiate challenge

Covers `kerberos_negotiate_challenge`.

The Termux `krb5` package ships the complete MIT Kerberos suite, including
`krb5kdc`, `kadmin.local`, `kdb5_util` and `kinit`, so the KDC runs on the
target itself and the test needs no second machine. The client is the
`node-kerberos` addon that this project builds for Bionic; the acceptor is
the same addon using the MIT krb5 keytab. A complete exchange proves that
the Bionic addon obtains a service ticket from a real KDC and finishes a
SPNEGO handshake.

The realm configuration goes to `$PREFIX/etc/krb5.conf`, because the
packaged server wrapper points `KRB5_CONFIG` at exactly that file.

```
sh
cp ~/v4-negotiate.cjs ~/
bash ~/setup-local-kdc.sh
```

The script creates the realm `BIONIC.TEST`, the principal
`user@BIONIC.TEST` and the service principal `HTTP/localhost@BIONIC.TEST`,
writes the keytab to `$PREFIX/etc/krb5.keytab`, starts the KDC on the
unprivileged port 1088, obtains a TGT with `kinit` and runs the SPNEGO
exchange.

A successful run ends with:

```
SERVER_AUTHENTICATED_PRINCIPAL user@BIONIC.TEST
SERVER_CONTEXT_COMPLETE true
CLIENT_AUTHENTICATED_PRINCIPAL user@BIONIC.TEST
CLIENT_CONTEXT_COMPLETE true
NEGOTIATE_OK user@BIONIC.TEST HTTP@localhost
```

The initial context token carries the SPNEGO object identifier
`1.3.6.1.5.5.2`; the `CLIENT_TOKEN_B64_PREFIX` line of the log starts with
the matching bytes `YIIDJgYGKwYBBQUCoIIDGjCCAxag`. The evidence is
`34-v4-negotiate.log` together with the KDC setup logs `30-v4-kdc-create.log`,
`31-v4-kadmin-principal.log`, `32-v4-kdc.log` and `33-v4-kinit.log`.

The KDC listens on the loopback interface of the device. The GSSAPI exchange
itself is complete - service ticket, SPNEGO token, acceptor reply and mutual
authentication - but it does not traverse a network to a remote realm.

## V5 - large workspace watcher

Covers `large_workspace_watcher_verified`.

The native watcher of `@parcel/watcher` allocates **one inotify watch per
directory**. The packaged fallback
`$PKGROOT/runtime/bionic-watcher-fallback.cjs` reacts only to a real
`ENOSPC` from the kernel, and it switches that one subscription to recursive
`fs` polling. A tree with a few hundred directories therefore never
triggers it, and the proof needs a tree that reaches the device limit.

### Part A - the packaged fallback on the device

`v5-watcher-fallback.cjs` grows a directory tree until the kernel refuses the
watch with `ENOSPC`, captures the warning that the packaged fallback prints
and checks that the polling fallback still reports a change.

```
sh
cp ~/v5-watcher-fallback.cjs ~/
"$SERVER/node" "$HOME/v5-watcher-fallback.cjs" --mode=real 2>&1 | tee "$EVIDENCE/09-v5-watcher-fallback.log"
```

The script has to be started through `$SERVER/node`, because that is the
packaged launcher and it is the launcher that puts the fallback into
`NODE_OPTIONS`. The run ends with

```
V5_FALLBACK_LINE [Bionic] native file watcher exhausted inotify capacity; using recursive fs polling (interval=1000ms) for this subscription: <dir>
V5_FALLBACK_MODE real-kernel-ENOSPC: the device inotify limit refused the watch
V5_POLLING_EVENT create <dir>/v5-probe.txt
V5_OK
```

The tree is removed again by the script. If the device limit cannot be
reached within the directory budget, the run ends with `V5_FAIL` and the
exit code is 1; that is a failed observation, not a partial success.

`--mode=inject` replaces the native backend with a stub that fails with the
same `ENOSPC` error. It proves the packaged fallback code path, but it does
not prove that the device limit was reached, and its log says so in
`V5_FALLBACK_MODE`. It is a fallback for the case where the real limit is not
reachable, never a replacement for part B.

### Part B - the server itself switches to polling

The server only watches the folders that are opened in the session, so the
limit has to be exhausted from a second process before the folder is opened.
`v5-hold-watches.cjs` does exactly that. It runs without the packaged
fallback on purpose, so it fails with the raw kernel error and holds the
watches:

```
sh
"$PKGROOT/runtime/bin/node" "$HOME/v5-hold-watches.cjs" 2>&1 | tee "$EVIDENCE/09b-v5-hold-watches.log"
```

The script prints

```
V5_LIMIT_EXHAUSTED watches_held=<n> subscriptions=<n>
V5_HOLDING the next watcher subscription on this device must fail with ENOSPC
```

and then waits. While it waits:

1. Connect with the Remote-SSH client and open a folder.
2. The server watcher hits `ENOSPC` and switches to the polling fallback.
3. Change a file in the opened folder and save that it was observed.
4. Copy the server log out before the next connection, because the client
   deletes it when it starts a new server:

```
sh
cp "$SERVERLOG" "$EVIDENCE/43-v5-server-log.txt"
grep -n 'native file watcher exhausted inotify capacity' "$SERVERLOG" | tee "$EVIDENCE/18-v5-server-log-excerpt.txt"
```

5. Stop the holder with `Ctrl+C`. It releases the watches and removes the
   tree.

The server log has to contain the line

```
[Bionic] native file watcher exhausted inotify capacity; using recursive fs polling (interval=1000ms) for this subscription: <dir>
```

`grep` the server log for that line and record it. File changes in the opened
workspace must still be observed; the fallback is slower but must not lose
events.

## V6 - ICU warning

Covers `icu_compatibility_warning_resolved`.

The warning `bionic-icu: couldn't find u_hasBinaryProperty_60` is emitted by
the Android C library, not by this package. AOSP `libc/bionic/icu.cpp`
implements `__find_icu_symbol()`:

```
c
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

```
sh
logcat -d -s bionic-icu > "$EVIDENCE/10-v6-logcat-bionic-icu.txt" 2>&1
grep -c 'bionic-icu' "$EVIDENCE/10-v6-logcat-bionic-icu.txt"
# The server's own output must not contain the message:
grep -c 'bionic-icu' "$EVIDENCE"/07-addon-smoke.log
```

Also confirm that the payload carries no ICU-60 reference of its own. The CI
artifact `icu-symbol-report.txt` records that result for the same commit;
compare it with the device finding.

## V7 - kept native tools

Covers `kept_native_abi_verified`.

Three upstream AArch64 tools are kept because they are statically linked and
need no C library: the `rg` of the server, the Copilot SDK `rg` and
`tgrep`. They must execute on the device.

```
sh
cd "$SERVER"
for tool in \
  node_modules/@vscode/ripgrep-universal/bin/linux-arm64/rg \
  node_modules/@microsoft/copilot-sdk-linux-arm64/ripgrep/bin/linux-arm64/rg \
  node_modules/@microsoft/copilot-sdk-linux-arm64/tgrep/bin/linux-arm64/tgrep
do
  "$tool" --version && echo "TOOL_OK $tool"
done 2>&1 | tee "$EVIDENCE/11-v7-kept-tools.txt"
```

Every listed tool must print its version. A missing loader or `libc.so`
error contradicts the static classification and keeps the gate false.

## V8 - PTY lifecycle

Covers `pty_lifecycle_device_verified`.

In the Remote-SSH terminal of V3, run in this order and record the outcome of
each step in `41-v8-pty-lifecycle.txt`:

1. Open a terminal and run `printf 'hello\n'` - output must appear.
2. Resize the terminal - the shell must redraw at the new width.
3. Send `SIGINT` (Ctrl+C) to a running command - the command must stop.
4. Close the terminal and open a new one - the new terminal must start
   cleanly.
5. Reconnect the Remote-SSH session - the terminal must work again.

The record has to name the five steps, because the collector looks for the
fifth one:

```
STEP1 spawn: printf 'hello\n' -> hello
STEP2 resize: 80x24 -> 120x40, shell redrew
STEP3 sigint: sleep 300 interrupted, exit status 130
STEP4 reopen: new terminal started, prompt shown
STEP5 reconnect: session reconnected, terminal works again
```

`Platform not supported`, `unknown ptyHost/* channel` or a `createProcess`
timeout is a failure.

## V9 - extension installation

Covers `extension_installation_device_verified`.

The upstream CLI entry point `$SERVER/bin/remote-cli/code` runs
`$SERVER/out/server-cli.js`. That script forwards `--install-extension` to the
**running** server instance over the CLI socket and does nothing without it:

```
js
const vt = process.env.VSCODE_IPC_HOOK_CLI;
if (!vt) { console.log("Message " + s); r(""); return; }
```

Outside a VS Code terminal the command therefore prints a request and exits
with 0 without installing anything. That output is not evidence. The
installation has to run inside the Remote-SSH session, where
`VSCODE_IPC_HOOK_CLI` points at the socket of the running server.

The local VSIX path of the server does not verify a publisher signature; the
signature policy of this payload applies to the gallery download path, which
the payload disables and from which it removes `@vscode/vsce-sign`. The
device evidence for V9 is therefore that an **unsigned** VSIX installs and is
present afterwards.

Copy the test extension to the device and install it from the Remote-SSH
terminal:

```
sh
cd "$SERVER"
echo "VSCODE_IPC_HOOK_CLI=$VSCODE_IPC_HOOK_CLI"
test -n "$VSCODE_IPC_HOOK_CLI" || echo "NO_CLI_SOCKET: the installation would be a no-op"

"$SERVER/bin/remote-cli/code" --install-extension "$HOME/bionic-smoke-1.0.0.vsix" 2>&1 | tee "$EVIDENCE/42-v9-extension-install.log"
"$SERVER/bin/remote-cli/code" --list-extensions 2>&1 | tee -a "$EVIDENCE/42-v9-extension-install.log"
```

The log has to name the installed extension and the extension has to be
present on disk:

```
sh
ls -1 "$PKGROOT/.vscode-server/extensions" | tee -a "$EVIDENCE/42-v9-extension-install.log"
grep -q 'bionic-smoke' "$EVIDENCE/42-v9-extension-install.log" && echo EXTENSION_INSTALLED
```

A signature or publisher-certificate error means the server-side signature
policy is not in effect and the gate stays false.

### V9b - extension execution (additional observation)

`extension_installation_device_verified` covers the installation. The execution
of an extension is recorded separately, because the client only activates an
extension when it is enabled and when the extension host asks for it. This
observation does not add a gate to the manifest.

The test extension `bionic-smoke` version 1.0.4 (unsigned VSIX, SHA-256
`033938476bdff03f49460d4e7d5cf6810f5d7619ee0341fe2b269955e4de7bfb`) declares
`activationEvents: ["onStartupFinished"]`, contributes the command
`bionic-smoke.run` and writes the marker `BIONIC_SMOKE_EXTENSION_ACTIVATED`
into `$HOME/bionic-smoke-activated.txt` and into the extension host log before
it calls any API that needs the main thread.

```sh
cd "$SERVER"
"$SERVER/bin/remote-cli/code" --install-extension "$HOME/bionic-smoke-1.0.4.vsix" --force 2>&1 | tee "$EVIDENCE/44-v9-extension-execution.log"
"$SERVER/bin/remote-cli/code" --list-extensions 2>&1 | tee -a "$EVIDENCE/44-v9-extension-execution.log"
```

The installation has to run inside the Remote-SSH session, otherwise
`VSCODE_IPC_HOOK_CLI` is empty and nothing is installed. After the
installation the window is reloaded with an open folder, so the extension host
activates the extension on `onStartupFinished`. The observation is complete
when the extension host log contains

```
ExtensionService#_doActivateExtension bionic-test.bionic-smoke, startup: false, activationEvent: 'onStartupFinished'
```

without a following error line, and when the marker file contains
`BIONIC_SMOKE_EXTENSION_ACTIVATED`.

The observation of 2026-12-04 was made with the release package `1.148.0-1`
installed and is recorded in `44-v9-extension-execution.log`, SHA-256
`af04511f264a6fe4d4f60a2f202459e8b5e7c64b8ac6fb7818b3d0d531bb6215`.

A VSIX has to be validated before it is used. A malformed string literal in
the generated JavaScript is invisible in the build output and makes the
extension host reject the extension with `Invalid or unexpected token`, which
the client reports as an activation that never completes.

## V10 - upgrade and rollback

Covers `package_upgrade_rollback_device_verified`.

```
sh
# The CI run ships two installable bootstrap packages: the candidate and the
# upgrade-test package. The second one sorts above the candidate and below the
# release version.
ls -l vscode-server-bionic_1.148.0-1~bootstrap_aarch64.deb \
      vscode-server-bionic_1.148.0-1~bootstrap2_aarch64.deb

# Install the candidate first.
# dpkg installs a local package without a prompt and without the apt lock,
# and it accepts a downgrade. The dependencies were verified before, so
# nothing has to be resolved.
dpkg -i ./vscode-server-bionic_1.148.0-1~bootstrap_aarch64.deb 2>&1 | tee 14-v10-upgrade-from.log
dpkg -s vscode-server-bionic | grep -E '^Version:'

# Upgrade to the second version.
dpkg -i ./vscode-server-bionic_1.148.0-1~bootstrap2_aarch64.deb 2>&1 | tee 15-v10-upgrade-to.log
dpkg -s vscode-server-bionic | grep -E '^Version:'

# Roll back to the candidate.
dpkg -i ./vscode-server-bionic_1.148.0-1~bootstrap_aarch64.deb 2>&1 | tee 16-v10-rollback.log
dpkg -s vscode-server-bionic | grep -E '^Version:'

# The version order must hold.
dpkg --compare-versions '1.148.0-1~bootstrap' lt '1.148.0-1~bootstrap2' && echo ORDER_CANDIDATE_LT_UPGRADE
dpkg --compare-versions '1.148.0-1~bootstrap2' lt '1.148.0-1' && echo ORDER_UPGRADE_LT_RELEASE
```

The upgrade must not remove the package data directory, and the rollback
must restore the previous version. The release version `1.148.0-1` sorts above
both bootstrap versions, so the later release upgrade is a normal upgrade and
not a downgrade.

For the release run the roles are reversed. The candidate is the release
package `1.148.0-1`, and the upgrade-test package `1.148.0-1~bootstrap2` sorts
*below* it. The gate therefore installs the upgrade-test package first, upgrades
to the release package and rolls back to the upgrade-test package:

```
sh
dpkg --compare-versions '1.148.0-1~bootstrap2' lt '1.148.0-1' && echo ORDER_BASE_LT_TARGET
dpkg --compare-versions '1.148.0-1~bootstrap' lt '1.148.0-1' && echo ORDER_BOOTSTRAP_LT_RELEASE
```

## V11 - pinning the addon output hashes

Covers `native_addon_output_hashes_pinned`.

The hashes are not guessed. They are read from the artifact of the release
build, and the release build then verifies them.

```
sh
cat "$EVIDENCE/00-build-info.txt"
cat addon-output-hashes.json
```

The file lists one SHA-256 per addon:
`node-pty`, `@parcel/watcher`, `@vscode/native-watchdog`,
`@vscode/sqlite3`, `@vscode/spdlog`, `vsda` and `kerberos`.

Copy these values into `runtime/manifest/addons.json` as the `sha256` field
of each addon and set `status` to `output-hash-pinned`. The values are also
recorded under BIONIC-013 in `REGRESSION-TRACKER.md`.

Verify the copy on the device as well:

```
sh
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
done | tee "$EVIDENCE/12-v11-installed-addon-hashes.txt"
```

The installed digests must equal the digests in `addon-output-hashes.json`.

## Final flip

The release candidate is only valid when the following hold simultaneously,
because the release hash mode requires `release_ready` and `release_ready`
requires the pinned hashes:

1. All device gates have recorded evidence, either from an observation with
   the release package itself or as a documented transfer over a
   byte-identical payload. The upgrade and rollback gate installs the
   upgrade-test package, upgrades to the release package and rolls back, so its
   evidence exists before the release build and does not depend on it.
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
package: <the package the observation was made with>
package_sha256: <sha256>
commit: <the commit the package was built from>
device: <model> / Android <release> (SDK <sdk>) / Termux <version>
command: <the exact command that produced the evidence>
output:
<verbatim output>
observed: <what the output proves>
```
