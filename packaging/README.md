# Termux `.deb` packaging

`build-deb.sh` creates `vscode-server-bionic_<version>_aarch64.deb` from a
fully assembled package staging root. It does not download upstream files or
compile native addons; those are responsibilities of the runtime assembly
pipeline and must finish before this packaging stage is invoked.

## Staging contract

The caller supplies `STAGE_ROOT` with this layout:

```text
$STAGE_ROOT/
└── lib/vscode-server-bionic/
    ├── runtime/bin/node
    ├── runtime/lib/*.so
    └── server/
        ├── node -> ../runtime/bin/node
        ├── product.json
        ├── out/server-main.js
        └── node_modules/... (six upstream addons plus the Rust vsda addon)
```

The builder verifies the Node SHA-256, all six upstream addon artifacts,
the project-owned `vsda` artifact, every patch descriptor hash, patch-chain
continuity and the final result hash once per target, the VS Code Server
commit, the Bionic extension-signature policy, the exact Copilot exclusion, and
the final native ELF inventory. Addon replacement paths are relative to the
complete payload root: `server/<artifact-path>`; the bundled Node path is
`runtime/bin/node`. All seven addon output hashes are explicitly
bootstrapped on the first CI run and recorded in build provenance; they must be
reviewed and promoted into the manifest before release. Any missing or
mismatched pinned input aborts the build.

The package installs only under `$PREFIX`. Its Remote-SSH tree is
`$PREFIX/lib/vscode-server-bionic/.vscode-server/bin/<commit>`. The installed
Node wrapper forces `VSCODE_AGENT_FOLDER` to the package-owned
`$PREFIX/lib/vscode-server-bionic/.vscode-server`, keeping `$HOME/.vscode-server`
separate even when that directory already contains another server installation.
Set the local
VS Code setting `remote.SSH.serverInstallPath` for this SSH host to
`/data/data/com.termux/files/usr/lib/vscode-server-bionic`. Remote-SSH then uses
the packaged `.vscode-server` tree without modifying the existing
`$HOME/.vscode-server`.

Add this to the local VS Code `settings.json`, replacing the key with the SSH
host alias from the local SSH config:

```json
{
  "remote.SSH.serverInstallPath": {
    "your-termux-host-alias": "/data/data/com.termux/files/usr/lib/vscode-server-bionic"
  }
}
```

## Build

```sh
# First, non-release bootstrap build while all seven addon hashes are pending:
ADDON_HASH_MODE=bootstrap \
PACKAGE_VERSION=1.148.0-1~bootstrap \
STAGE_ROOT=/absolute/path/to/stage \
OUT_DIR=/absolute/path/to/output \
bash packaging/build-deb.sh

# A release build is permitted only after every addon hash and release gate is set:
# ADDON_HASH_MODE=release PACKAGE_VERSION=1.148.0-1 ...
```

The package's `code-server-bionic` command invokes the bundled Node runtime
and server entrypoint.

## Install on Termux

```bash
pkg install libc++ openssl c-ares libsqlite zlib krb5
dpkg -i ./vscode-server-bionic_1.148.0-1~bootstrap_aarch64.deb
```

The package bundles Node 24.22.3 and ICU 79.1; it does not compile anything on
the device. The dependency list above matches the package control metadata.
Runtime assembly and device-side Remote-SSH validation remain separate
required release gates.

The package builder verifies every descriptor and patch-chain link, then checks
the final hash for each target exactly once before applying the dynamic signature
call-site transform. This is required because `server-main.js` has three ordered
patches and its final hash cannot equal each intermediate result hash. It then
removes `@vscode/vsce-sign` and verifies the transformed bundle and final ELF
inventory before creating the `.deb`. This ordering prevents the dynamic
transformation from invalidating the exact-byte patch manifest hash.

Kerberos uses the Termux `krb5` package. The wrapper selects
`$PREFIX/etc/krb5.conf` only when that file exists; it does not create or
overwrite a configuration. An explicit `KRB5_CONFIG` environment setting is
preserved. Configure the realm/KDC on the device before testing a real GSSAPI
Negotiate challenge.
