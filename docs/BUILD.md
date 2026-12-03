# Build process

## Release policy

The release artifact is a prebuilt Termux AArch64 `.deb`. The target device must
not compile Rust/C++ or download build dependencies during installation. The
package installs under `$PREFIX`; its Node wrapper forces `VSCODE_AGENT_FOLDER`
to the package-owned `.vscode-server` tree and does not reuse or modify
`$HOME/.vscode-server`.

## Build entrypoint

The full build is `ci/assemble-termux-runtime.sh`. It is designed to run only
inside the pinned `termux/termux-docker:aarch64` image on an AArch64 GitHub
runner. Before creating build directories or invoking the Termux package
manager, it requires a Docker/Podman marker and an exact `TERMUX_IMAGE` value
matching the image digest in `ci/toolchain.lock.json`. Direct execution on the
Termux host is rejected. The clean container bootstrap does not provide
`python3`, so the image/digest and Android Rust-std package pin needed for the
preflight are read from the lock file by a strict Bash-only parser. The
container identity and build-path guards run before `pkg update`; only after
those checks does the assembly install Python and the remaining build tools.
Python's installed version is then checked against the lock file. The
`.github/workflows/ci.yml` workflow runs metadata/static gates and then this
build.

Source provenance is resolved on the GitHub runner, not by assuming that Git
is present in the freshly bootstrapped Termux image. The runner rejects a dirty
checkout, obtains the full commit SHA and commit timestamp, and passes both to
the container. The assembly validates the supplied SHA and the explicit clean
worktree assertion, records that identity in build metadata, and runs directly
from the read-only `/workspace` mount. Local assembly without those CI values
still requires a real clean Git checkout. This ordering is required because
`git` is installed as a build dependency inside the Termux container and is
not available during the initial bootstrap.

The pinned image starts every command through `/entrypoint.sh`, which switches
to the `system` user with `su -s env system -- -i ...`. The `env -i` empties
the environment, and the entrypoint restores only `ANDROID_DATA`,
`ANDROID_ROOT`, `HOME`, `LANG`, `PATH`, `PREFIX`, `TMPDIR`, `TZ` and
`TERM`. A build input that is only supplied with `docker run --env` therefore
never reaches the build. The image reference, the commit timestamp, the commit
SHA and the clean-worktree assertion travel to the container login shell as
positional arguments and are re-exported there before the assembly starts. The
assembly fails closed when the verified source commit arrives without its
timestamp, because a silently defaulted timestamp would break the
reproducibility of the package. `tests/ci/check-container-env-forwarding.sh`
replays that entrypoint environment and proves that every build input reaches
the assembly.

The container image is pulled in a separate workflow step, with retries for a
throttled registry, and the digest of the pulled image is verified against the
pinned digest before the first build starts. The complete lock-file byte
sequence is SHA-256-pinned in
`ci/toolchain-lock.sh` and verified before the image guard or package-manager
activity. Updating `ci/toolchain.lock.json` therefore requires an intentional,
reviewed update of that digest and its regression test. `TMPDIR` is resolved
through symlinks and must remain at or below `$PREFIX/tmp`; it is validated
before `mkdir -p` creates it. `WORK_DIR` is also forbidden from equaling or
containing `TMPDIR`, because assembly recursively removes `WORK_DIR` before
building. Both independent Docker invocations explicitly pass the pinned
`TERMUX_IMAGE` value into the container.

The container mirrors the device layout of the Android platform libraries: the
image installs the `aosp-libs` package and symlinks `/system` to its tree, so
`/system/lib64` holds the same platform libraries that a device provides.
Every shared object a native addon needs is classified as a Bionic core
library, a public Android platform library or a shared object of the Termux
prefix. The Termux prefix ships neither `libc.so`, `libm.so`, `libdl.so` nor
`liblog.so`; all four are platform libraries that the device resolves from
`/system/lib64`.

The assembly stages are:

1. Install and version-check the Termux toolchain: Node 24.22.3, bootstrap
   npm 12.2.3, npm CLI 11.20.0 pinned by Git commit, its lockfile-pinned
   node-gyp 12.4.0, Clang 21.1.8, Rust 1.100.1, the separately pinned
   `rust-std-aarch64-linux-android` package 1.100.1, Python 3.14.10,
   CMake 4.5.1 and GNU Make 4.4.1. Before the installation, a preflight checks
   every pinned Termux package against the repository: the pinned version must
   still be published there, otherwise the build stops with the published
   versions named instead of failing inside the package manager. The pinned
   version does not have to be the repository candidate. The toolchain lock
   pins the exact versions the device evidence was collected with, and the
   packaged runtime carries its own pinned Node binary instead of the one a
   device would install from the repository, so a newer candidate leaves the
   pin and the verified payload untouched. The check reads `apt-cache madison`,
   whose output pads the package name and the version to a fixed width and
   right-aligns both fields; the version is therefore read by splitting on the
   pipe and trimming the field, never by a fixed field index. Every pinned
   package is then requested at its pinned version, because `apt-get install`
   without a version constraint installs the repository candidate. The version
   check after the installation compares the installed package version with
   the toolchain lock and fails closed on a mismatch.

The build does not use the Termux `pkg` wrapper. That wrapper replaces the apt
source with a randomly chosen mirror before it updates the index and again
before it installs, and mirrors can lag behind the canonical repository by
days, so the pinned versions could be reported as unavailable although the
canonical repository publishes them. The repository itself is pinned in
`ci/toolchain.lock.json` (`termux_repository`), written into the apt source
list before the index is updated, and the build uses `apt-get` directly. The
lock digest covers the repository as well, so changing it requires a reviewed
lock update. The Android target `std`, `core` and `alloc`
   `.rlib` files are checked before compilation. The compiler versions are
   read from the toolchain lock: the installed `clang` package version and
   the version in its banner are checked separately, because Termux reports
   the AOSP base version in the banner and the package version in the
   repository. The Termux `getconf` package (0.6-1) is installed and checked; the runtime
   package depends on it because Remote-SSH bootstrap queries `getconf LONG_BIT`.
   The MIT krb5 package
   (`krb5` 1.22.3) is installed at its pinned version as well: it supplies
   the `gssapi/gssapi.h` headers and runtime libraries for the kerberos
   build. The addon is linked against the Termux-provided SONAMEs; its
   transitive `libcom_err.so.3` dependency is resolved by the Termux loader.
2. Download the Node 24.22.3 and ICU 79.1 Termux packages and verify their
   package SHA-256 values from `runtime/manifest/runtime.json`.
3. Download the official VS Code Server 1.148.0 Linux AArch64 archive for the
   commit in `runtime/manifest/patches.json`; extract safely and verify both
   version and commit in `product.json` before touching server files.
4. Apply all four exact-byte patches: three to `out/server-main.js` and one
   to `extensionHostProcess.js`. Each patch checks descriptor
   hash, expected source hash (upstream for the first patch and the preceding
   result for chained patches), replacement occurrence count and resulting
   hash. A base mismatch aborts; no fuzzy patching is permitted. The package
   builder verifies the final result hash once per target (the last hash in each
   ordered chain) before applying the separate signature policy. That policy
   patches the compiled `downloadExtension()`
   method in `out/server-main.js` to force its mutable verification parameter to false
   immediately before the downloader call and later rejection branch. This
   overrides the client-side setting for this server profile. The transform
   fails closed unless exactly one compiled downloader call and its reused
   verification flag are found. The upstream 1.148.0 bundle is minified and
   declares the awaited result with a destructuring pattern and without a
   space after the keyword, so the transform accepts that declaration shape
   and still refuses a declaration that binds the verification flag itself.
   The regression fixture is the verbatim upstream method of the pinned
   archive, and the transform was validated against the complete downloaded
   1.148.0 bundle.
5. Exclude the GitHub Copilot extension and apply the exact native ELF policy.
   The policy removes the `vsce-sign` ELF. The package builder then applies the
   signature call-site transform and removes the now-unused
   `@vscode/vsce-sign` package. Bootstrap mode permits a non-release payload
   only if every ELF has a resolved disposition.
6. Fetch the six upstream addon sources from full Git commit pins or the
   npm tarball with its SHA-512 SRI. For Git dependencies, initialize and verify
   all recursively pinned submodules before compilation (including spdlog's
   vendored header dependency). Verify each source package and the matching
   package in the server archive. Fetch only the exact, SRI-pinned
   `node-addon-api` headers needed by each build; runtime JS dependencies remain
   those from the official server archive. Compile against the pinned Termux
   Node headers using the pinned node-gyp source lock. The kerberos addon is
   built in link mode (`--kerberos_use_rtld=false`), so the linker records the
   SONAMEs of the MIT krb5 libraries it actually uses. The upstream package
   would otherwise load `libcom_err.so.2` by name, which Termux does not ship:
   MIT krb5 1.22.3 provides `libcom_err.so.3`.
   The pinned Termux Node headers set the gyp variable `OS=android`, and
   node-gyp copies those variables into the generated build configuration. An
   upstream build file that only selects its Unix implementation for
   `OS=="mac" or OS=="linux"` therefore compiles without its platform
   sources. The kerberos `binding.gyp` is such a file, so the manifest
   declares a hash-pinned source patch that adds the Android branch; it is
   applied to the verified upstream tree by `ci/apply-addon-source-patch.py`
   before the build and the build then fails closed unless the addon really
   links `libgssapi_krb5.so.2`.
7. Run Rust unit tests and build the project `vsda` Node-API addon using the
   committed `Cargo.lock` and `--locked`. Run the committed N-API/CLI smoke test;
   it verifies exports, round trips, tamper rejection and short-input behavior
   without depending on local reverse-engineering artifacts. The separate
   C++/WASM interoperability evidence remains a manual research result, not a
   CI build dependency. The Rust compiler and Android target standard-library
   package are version-checked independently.
8. Stage Node, ICU libraries, the Linux-platform compatibility shim, the
   official server tree and all seven native modules. Remove any glibc/musl
   optional `@parcel/watcher` prebuild packages so its pinned loader falls back
   to the locally built Bionic `build/Release/watcher.node`. The runtime preload
   switches only subscriptions whose native backend reports inotify exhaustion
   to recursive Node `fs` polling. The fallback does not use `fs.watch` and
   therefore does not allocate inotify watches. Remove the upstream glibc copy
   of the kerberos addon that the official archive keeps
   under `build/Release/obj.target/`, reject a kerberos build that carries
   glibc symbol versions, and require every dynamic dependency of the kerberos
   addon to be resolvable on the device: a Bionic core library, a public
   Android platform library or a shared object of the Termux prefix. Node's
   Android `common.gypi` adds `-llog` to every addon link line, so
   `liblog.so` is a regular dependency of every addon built here; Termux ships
   no `liblog` package and the device provides the library in
   `/system/lib64`. Run module
   load/functional smoke tests and inspect ELF architecture, interpreter and
   dynamic dependencies for glibc requirements.
9. Select addon hash mode automatically from the manifest. When all seven output
   hashes are explicitly pending, apply and verify the resolved ELF policy in
   bootstrap mode while keeping `release_ready=false`, then build a non-release
   `~bootstrap` package and
   emit `addon-output-hashes.json` with the hashes of the actual staged `.node`
   files. Once all seven hashes have been reviewed and committed to the manifest,
   the same entrypoint selects release mode and refuses any pending or
   mismatched hash. A mixed pinned/pending manifest is rejected. Every build
   compares each staged addon with its pinned hash:
   `ci/verify-addon-hashes.py` fails closed on a mismatch in both hash modes
   and additionally refuses a pending hash in release mode, so a pinned hash
   can never be decorative.
10. Recheck runtime, addon, patch and server identity data, build the `.deb`,
   install it in the Termux container, verify the bundled Node/platform shim,
   and remove it. The package is built with
   `dpkg-deb --root-owner-group --uniform-compression -Zxz --threads-max=1`.
   `dpkg-deb` selects the compression type with `-Z<type>`; it has no
   `--compression` long option in the published Termux dpkg 1.22.6-5 or in
   Debian dpkg 1.21.22, so a long form aborts the build. The regression test
   `tests/packaging/check-dpkg-deb-options.sh` compares every option that the
   packaging stage uses with the help output of the installed `dpkg-deb`. A sentinel confirms that `$HOME/.vscode-server` is unchanged.
   In bootstrap mode the packaging stage builds a second installable
   package, `1.148.0-1~bootstrap2`, next to the candidate
   `1.148.0-1~bootstrap`, and places it in the separate `upgrade-test`
   directory. The device test of the upgrade and rollback gate needs two real
   packages of different versions, and only the bootstrap mode can produce
   them before the release, because the release hash mode requires
   `release_ready`. The second version sorts above the candidate and below the
   release version `1.148.0-1`. Both packages come from one packaging
   invocation: the packaging stage transforms the staged server tree in place,
   so a second invocation would compare the already transformed
   `server-main.js` against the patch chain hash and abort the build.
11. Repeat the complete build in a second clean container. Require the two
    `.deb` files, build provenance and addon-output hash reports to be
    byte-for-byte identical, then upload the package, checksums, provenance and
    bootstrap hash report.

## Reproducibility and release gates

The source versions, Node/ICU package hashes and header-package SRI values are
pinned. Addon output hashes are learned only from the actual Bionic build
artifacts during the first bootstrap build; they are not guessed from upstream
source or device-probe files. The `~bootstrap` package is a diagnostic build
artifact, not a release. CI also publishes a deterministic `icu-symbol-report.txt`
that records legacy ICU-60 references found in the staged payload. The signature policy is part of the build provenance;
no extension-signature or publisher-certificate requirement is imposed in the
Bionic profile. `native-artifacts.json` requires fifteen independent evidence
flags: complete Termux assembly, all seven addon hashes pinned, two clean builds
byte-identical, device package install/remove, device runtime smoke, device
Remote-SSH, a real Kerberos Negotiate challenge, exact upstream signature-bundle
validation, Remote-SSH `getconf`, large-workspace watcher fallback, ICU warning
resolution, kept-native ABI proof, PTY lifecycle, extension installation, and
package upgrade/rollback. `tools/validate_manifests.py` prevents
`release_ready=true` while any flag is false or any kept ELF ABI is unknown.
Promote hashes only after review and complete every evidence gate before release. The device procedures that close the eleven device gates, the evidence record format and the atomic final flip are defined in [DEVICE-EVIDENCE.md](DEVICE-EVIDENCE.md). The addon pins, the fifteen evidence flags and `release_ready` must be flipped together, because the release hash mode refuses a manifest whose `release_ready` is not true.

The Termux container is pinned by digest. Node, ICU, npm, Clang, Rust, the
Android Rust std package, Python, CMake, Make and krb5 are version-checked;
other helper/package-manager versions are recorded in provenance but are not
all independently pinned in the lock. The two clean builds must therefore
still compare byte-for-byte. The GitHub runner refuses a dirty Git worktree;
the assembly records the host-verified source identity and
`source_worktree_clean=true`. The local fallback refuses a dirty checkout.
`SOURCE_DATE_EPOCH` must be a non-negative Unix timestamp. The official server archive is commit-pinned and its whole-archive
SHA-256 is pinned in `ci/toolchain.lock.json`; the build verifies that digest
before safe extraction, then verifies `product.json` and both patched-file
hashes. The build intentionally fails if a pinned package is unavailable or a
source/binary hash differs. Do not silently refresh hashes to make a failed
build pass.

A successful single CI build proves that the workflow produced a package; it
does not alone prove bit-for-bit reproducibility. Reproducibility requires two
independent builds from the same commit with matching `.deb` hashes. Device
installation, update/removal behavior and a real Remote-SSH connection remain
separate release gates.

The first patch for each target declares `base_provenance: verified_upstream`.
Every later patch to the same target names the preceding patch result with
`verified_prior_patch:<patch-id>`. The validator checks those provenance links
and source/result SHA-256 continuity; the application tool verifies every
intermediate result against the downloaded, whole-archive-pinned server tree.


The full historical regression inventory and per-item evidence status is maintained in [REGRESSION-TRACKER.md](../REGRESSION-TRACKER.md). Source tarballs intentionally omit `.git`; CI builds remain reproducible because the runner supplies a verified commit identity and timestamp. A source snapshot can be assembled only when its provenance values are supplied by a trusted caller; otherwise local assembly requires a clean Git checkout.
