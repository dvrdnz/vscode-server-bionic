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
        └── node_modules/... (five upstream addons plus the Rust vsda addon)
```

The builder verifies the Node SHA-256, all five pinned upstream addon
SHA-256 values, the `vsda` artifact's presence, patch descriptor hashes, and the
VS Code Server commit. The Rust `vsda` output hash is explicitly bootstrapped
on the first CI run and recorded in build provenance; it must be promoted into
the manifest before release. Any missing or mismatched pinned input aborts the
build.

The package installs only under `$PREFIX`. Its Remote-SSH tree is
`$PREFIX/lib/vscode-server-bionic/.vscode-server/bin/<commit>`. Set the local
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
PACKAGE_VERSION=1.148.0-1 \
STAGE_ROOT=/absolute/path/to/stage \
OUT_DIR=/absolute/path/to/output \
bash packaging/build-deb.sh
```

The package's `code-server-bionic` command invokes the bundled Node runtime
and server entrypoint.

## Install on Termux

```bash
pkg install libc++ openssl c-ares libsqlite zlib
dpkg -i ./vscode-server-bionic_1.148.0-1_aarch64.deb
```

The package bundles Node 24.22.3 and ICU 79.1; it does not compile anything on
the device. The dependency list above matches the package control metadata.
Runtime assembly and device-side Remote-SSH validation remain separate
required release gates.
