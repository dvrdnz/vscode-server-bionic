# Termux `.deb` packaging

`build-deb.sh` creates `vscode-server-bionic_<version>_aarch64.deb` from a
fully assembled multi-release package staging root. It does not download
upstream files or compile native addons; those are responsibilities of the
runtime assembly pipeline and must finish before this packaging stage is
invoked.

## Staging contract

The caller supplies `STAGE_ROOT` with this layout:

```text
$STAGE_ROOT/
└── lib/vscode-server-bionic/
    ├── runtime/
    │   ├── bin/node
    │   └── lib/*.so
    ├── shared-addons/node_modules/... (build outputs; staging only)
    └── .vscode-server/bin/
        ├── 661626d0e72f97806550790a98fb87116c9db825/
        │   ├── node -> ../../../runtime/bin/node
        │   ├── product.json
        │   ├── out/server-main.js
        │   └── node_modules/... (copies of shared-addons)
        └── fd90a6deb021003d28f232fd2199a70348aa3d28/
            ├── node -> ../../../runtime/bin/node
            ├── product.json
            ├── out/server-main.js
            └── node_modules/... (byte-identical copies of shared-addons)
```

The server directories are resolved from every `complete` entry in
`runtime/manifest/server-releases.json`. Each tree retains its own upstream
version and commit identity, patch manifest, native-artifact policy and
extension-exclusion policy. Before sharing native modules, assembly and
packaging both require each server's `package.json` to declare
`nativeBuild.runtime=node` and `nativeBuild.target=24.22.3`, matching the one
bundled Node runtime. The bundled Node/ICU runtime is assembled once and
copied once into the package. Every native addon is built once under
`shared-addons/<artifact-path>` and copied byte-for-byte into each server tree;
final policy verification compares each server copy with the common build
output and the pinned addon hash. `shared-addons/` is a build staging area and
is not installed as a third copy in the `.deb`.

The selected `SERVER_RELEASE_VERSION` controls the launcher's default server
commit. It does not limit the contents of the package: all complete catalog
releases are included. The Debian package version is based on the highest
included server version. The launcher accepts `VSCODE_SERVER_COMMIT` only when
it matches one of the packaged commits.

Before packaging, the builder verifies the shared runtime hashes, every
server's product identity and Node symlink, all shared addon copies, each
release's patch chain, the Bionic extension-signature policy, exact extension
exclusions and the final native ELF inventory. Any missing tree, changed copy,
unknown ELF, mismatched pin or incomplete release manifest aborts packaging.

## Candidate and release modes

- `bootstrap`: all addon output hashes are pending and every included native
  release gate is closed. This mode is only for the first hash-collection build.
- `candidate`: all addon output hashes are pinned, but at least one included
  native release gate remains closed. The package is installable for candidate
  testing but is not a release.
- `release`: all addon output hashes are pinned and every included native
  release gate is open.

The catalog's `manifest_status=complete` means the release-specific manifests
are complete and selectable; it does not open that release's native
`release_ready` gate. A multi-release package is a `candidate` until every
included release gate is ready.

## Installed layout and launcher selection

The package installs only under `$PREFIX`. Its shared runtime is
`$PREFIX/lib/vscode-server-bionic/runtime`; its server trees are
`$PREFIX/lib/vscode-server-bionic/.vscode-server/bin/<commit>`. Each server's
Node wrapper invokes the common runtime and forces `VSCODE_AGENT_FOLDER` to
the package-owned `$PREFIX/lib/vscode-server-bionic/.vscode-server`, keeping
`$HOME/.vscode-server` separate.

By default `code-server-bionic` launches the catalog-selected default commit.
To select another packaged server commit explicitly:

```sh
VSCODE_SERVER_COMMIT=fd90a6deb021003d28f232fd2199a70348aa3d28 code-server-bionic
```

Set the local VS Code `remote.SSH.serverInstallPath` for this SSH host to
`/data/data/com.termux/files/usr/lib/vscode-server-bionic`. Remote-SSH can then
use the commit-specific server directory already present in the package
without modifying an existing `$HOME/.vscode-server` installation.

## Build and installation

The assembly pipeline invokes packaging after every complete server tree has
been downloaded, archive-pinned, patched, pruned, native-policy checked and
populated with the same seven Bionic addon builds. Packaging itself does not
perform those build steps.

```sh
pkg install libc++ openssl c-ares libsqlite zlib krb5 getconf
dpkg -i ./vscode-server-bionic_<version>_aarch64.deb
```

The package bundles Node 24.22.3 and ICU 79.1; it does not compile anything on
the device. The dependency list above matches the package control metadata.
Runtime assembly, reproducible independent builds, package install/removal,
upgrade/rollback and real Remote-SSH/device validation remain separate
required release gates.

## Native addon build in GitHub Actions

The GitHub Actions `build-deb` job runs the standalone native-addon build in
its own invocation of the digest-pinned `termux/termux-docker:aarch64` image on
an `ubuntu-24.04-arm` runner. The build is therefore performed in the project's
AArch64 Termux/Bionic environment, not on a developer's local Termux install
and not on the glibc Ubuntu host.

The shared bootstrap installs Node from the exact `.deb` identified by
`runtime/manifest/runtime.json`. The Termux APT repository is rolling and may
remove the pinned historical package from its index; the configured HTTPS
mirror is therefore used only to fetch that exact package path. The download
must match the manifest's SHA-256 and its `dpkg-deb` Package, Version and
Architecture fields before APT is allowed to install it. All other pinned
Termux packages continue to be resolved from the locked APT repository.

`ci/build-termux-native-addons.sh` bootstraps the exact packages from
`ci/toolchain.lock.json`, fetches the locked addon sources, builds the six
upstream addons and the Rust `vsda` N-API addon, and stages the seven `.node`
files under the workflow's temporary build directory. It checks the AArch64
ELF ABI and Bionic/Termux library resolution, rejects GLIBC symbol versions,
and compares every output SHA-256 with `runtime/manifest/addons.json`. The
script does not learn or rewrite manifest hashes.

The workflow then compares the standalone build's hash report with the reports
from both independent full assembly builds. All three builds must produce the
same seven pinned addon hashes. This verifies the isolated native-addon path
without making it a replacement for server assembly or Debian packaging.
