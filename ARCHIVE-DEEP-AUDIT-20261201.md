# Bionic Model 3 archive audit — 2026-12-01

## Audit input

- Input archive: `bionic-model3-fullscope-repaired-candidate-20261201.tar(1).gz`
- Input SHA-256: `7de23d20e30ad77c2ed3268e282c712a7b5a7cba2063c2c578477bfcae439190`
- Tar members: 115 (94 regular files, 21 directories)
- Uncompressed regular-file content: 423,783 bytes
- The archive contains no `.git` metadata and intentionally excludes the local `native/vsda-re/` research workspace.
- The audit test runs generated five `__pycache__/*.pyc` files in the temporary inspection workspace; those caches were not present in the input archive and are excluded from the rebuilt output.

This report applies to the input archive above. It does not claim that the rebuilt output archive has the same digest.

The earlier Termux checkout output in this conversation reported `7 replace / 13 remove / 3 keep / 2 unresolved`, while this uploaded archive contains `8 replace / 14 remove / 3 keep / 0 unresolved`. Those are different source trees; the corrections below apply to this uploaded archive and must be overlaid into the checkout before its state can be considered equivalent.

## Defects found in the input archive

1. **Native replacement root mismatch.** Seven addon replacement paths were server-relative, but the assembly and package verifier supplied the complete payload as `--replacement-root`. The verifier therefore searched outside `payload/server/`.
2. **Patch-chain packaging verification was incorrect.** `packaging/build-deb.sh` compared the final `out/server-main.js` hash against every intermediate result hash in a three-patch chain. Only the last result hash can match the completed file.
3. **Bootstrap Debian version ordering blocked a normal release upgrade.** `1.148.0-1+bootstrap` sorts higher than `1.148.0-1`.
4. **Watcher unsubscribe race.** A legacy `unsubscribe(dir, callback)` during an unresolved native `subscribe()` could return without releasing the native handle when it later resolved.
5. **Patch provenance was mislabeled.** Two patches based on previous patch results claimed `verified_upstream`.
6. **Migration utility drift.** The native replacement migration omitted the Kerberos addon and generated server-relative paths despite payload-root verification.
7. **Documentation drift.** Patch-chain behavior, pipeline order, replacement roots, bootstrap instructions, and some local-only reverse-engineering references were stale.
8. **Audit-report provenance was stale.** The report included in the input archive referred to a different archive digest (`e7076f0c…`), file count, and filename.

## Corrections applied to this rebuilt candidate

- Addon replacement paths are now `server/<artifact-path>`; the bundled Node replacement remains `runtime/bin/node`.
- `tools/apply_patches.py --verify-final` verifies descriptor hashes, chain continuity, server identity, and one final result hash per target. Packaging uses this mode before the signature transformation.
- Bootstrap package versions now use `~bootstrap`, which sorts before the release version.
- The watcher fallback closes a native subscription that resolves after legacy unsubscribe and ignores callbacks after closure. A regression test reproduces this race.
- Chained patch provenance now names the preceding patch result. Manifest validation verifies descriptor bytes, identity, hash agreement, and chain provenance.
- The native replacement migration includes Kerberos and uses payload-root-relative paths.
- The signature-policy transformer now proves that its verification flag is a mutable method parameter and rejects `const` flags rather than risking an invalid assignment.
- The rebuilt archive is emitted without transient Python bytecode caches generated during the audit.
- Tests and documentation were updated to cover these contracts; stale one-off install instructions are explicitly marked superseded.

## Verification evidence for the rebuilt source tree

- `tools/validate_manifests.py`: PASS; seven JSON manifests and their local shim/patch descriptor digests validated.
- `python3 -m unittest discover -s tests -v`: PASS, 17/17.
- `node tests/native/bionic-watcher-fallback.test.cjs`: PASS.
- All 13 CI/packaging shell contract suites: PASS.
- Python AST, all JSON, Bash syntax, and Node syntax checks: PASS.
- Relative Markdown link audit: 0 broken links.
- Native artifact policy structural check: PASS; 25 entries, 25 unique paths, 8 replace, 14 remove, 3 keep, 0 unresolved/conditional.
- Native replacement-root fixture: PASS for both `--verify-replacements` and `--verify-final` using a `payload/server/node_modules/...` layout.
- Patch-chain final-hash tests: added for final result selection and disconnected-chain rejection.
- Watcher immediate-unsubscribe race test: PASS; late native handle released exactly once and late callback ignored.
- Signature-policy mutability fixture: PASS; a `const` verification flag is rejected before modification.
- Debian version ordering check: `1.148.0-1~bootstrap` is lower than `1.148.0-1`.
- Full native assembly, `.deb` build, two-build reproducibility check, and physical Termux device validation have **not** been run in this audit environment.

## Release state

`release_ready` remains `false`. Seven addon output hashes are pending and all 15 required build/device evidence gates remain open. The bootstrap candidate is not a release. No claim is made for Kerberos Negotiate, Remote-SSH on a physical device, ICU compatibility, large-workspace watcher performance, extension installation, or upgrade/rollback behavior.


## Follow-up pipeline provenance correction — 2026-12-01

The latest supplied Actions log showed a successful Termux bootstrap followed
by `ERROR: assembly requires a Git checkout`. Source inspection established
that `ci/assemble-termux-runtime.sh` invoked `git rev-parse` before its later
`pkg install` step installed Git. The bootstrap log listed the installed
postinst packages and did not list Git. The previous theory that `cp -a
/workspace/.` necessarily omitted `.git` was not supported: that command copies
dotfiles when they are present.

The pipeline now resolves the clean commit and timestamp on the GitHub runner,
passes them as verified source-provenance inputs, mounts the checkout read-only
at `/workspace`, and invokes the assembly from that mount. Local builds without
those inputs still require a clean Git checkout. `SOURCE_DATE_EPOCH` is checked
for a non-negative integer value.

Additional checks completed on the corrected tree:

- Source-provenance regression: PASS, including a simulated bootstrap PATH with
  no Git executable, malformed SHA rejection, clean assertion rejection, and
  local clean/dirty Git fallback.
- End-to-end pipeline contract: PASS, including both source-identity handoffs,
  host dirty-tree checks, direct read-only source execution, and no copied
  source checkout.
- Python unit tests: PASS, 17/17.
- Manifest validation: PASS, seven manifests.
- Node watcher fallback test: PASS.
- Bash/POSIX shell syntax, Python compilation, JSON parsing, Node syntax, and
  YAML parsing for all three workflows: PASS.
- The 14 shell contract suites were executed individually; all completed with
  PASS, including build-path, container, bootstrap, ELF, ICU, native artifact,
  extension exclusion/signature, Model 3, pipeline/provenance, packaging,
  Termux-prefix, and getconf contracts.

No Termux AArch64 assembly, native compilation, `.deb`, two-build reproducibility
comparison, or physical-device validation was performed. The 15 release gates
and seven addon output hashes remain pending; this is not a release-ready build.

## Follow-up kept-tool ABI correction — 2026-12-02

The three kept AArch64 tools were still classified `abi=unknown` in
`runtime/manifest/native-artifacts.json`, which kept the release gate
`kept_native_abi_verified` closed for a reason that turned out to be
unfounded. Measurement against the pinned upstream archive
(`7de23d20e30ad77c2ed3268e282c712a7b5a7cba2063c2c578477bfcae439190`,
commit `661626d0e72f97806550790a98fb87116c9db825`) shows that

- `node_modules/@vscode/ripgrep-universal/bin/linux-arm64/rg`,
- `node_modules/@microsoft/copilot-sdk-linux-arm64/ripgrep/bin/linux-arm64/rg`,
- `node_modules/@microsoft/copilot-sdk-linux-arm64/tgrep/bin/linux-arm64/tgrep`,
- `extensions/copilot/node_modules/@github/copilot/sdk/ripgrep/bin/linux-arm64/rg`,
- `extensions/copilot/node_modules/@github/copilot/sdk/tgrep/bin/linux-arm64/tgrep` and
- `extensions/copilot/node_modules/@github/copilot/tgrep/bin/linux-arm64/tgrep`

are statically linked: `file` reports `statically linked`, the ELF type is
`EXEC`, there is no PT_INTERP segment, there is not a single DT_NEEDED entry,
there is no `__libc_start_main` reference and no GLIBC_ symbol version. The
build toolchain traces are the Alpine/musl GCC 13.2.1 and the Rust target
`aarch64-unknown-linux-musl`. A statically linked binary therefore depends on
no C library at all and executes unchanged on Bionic; the three `rg` copies
are byte-identical to each other, as are the two `tgrep` copies.

The corrections applied in this revision:

- The six entries are classified `abi=static-musl` instead of `abi=unknown`,
  and their upstream bytes are pinned by SHA-256 in the manifest.
- `ci/native-artifact-policy.py` parses the program headers and the dynamic
  table of every artifact classified as static and rejects it unless it has
  neither an interpreter nor a single dynamic dependency. The pinned upstream
  digest is verified in the same pass. Both checks run in the upstream
  inventory pass and in the final payload verification.
- `tools/validate_manifests.py` and `tests/ci/check-native-artifact-policy.py`
  reject an unknown ABI classification, so a typo cannot silently disable the
  enforcement, and require the pinned digest for every static artifact.
- A kept artifact with an unknown ABI is now rejected unconditionally instead
  of only when `release_ready` is true.
- `tests/ci/check-native-artifact-policy.sh` covers the new behaviour with four
  fixtures: a genuinely static artifact is accepted, an artifact with a PT_INTERP
  segment is rejected, a mismatched upstream digest is rejected, and a static
  artifact without a pinned digest is rejected.
- `tests/test_release_gates.py` constructs its unknown-ABI scenario explicitly
  instead of relying on the shipped manifest still containing one.

Verification evidence for this revision:

- The complete CI validate job passes: 21 steps, no failures.
- `python3 -m unittest discover -s tests`: PASS, 17/17.
- The policy engine ran against the real pinned upstream archive: the
  inventory matched all 25 entries, the static classification and the pinned
  digests of the kept tools were verified on the real files, and no artifact
  remained unclassified.
- `--apply --bootstrap` against a copy of the same archive removed all 14
  `remove` artifacts and retained every `keep` and `replace` artifact.

`release_ready` remains `false` and `kept_native_abi_verified` remains
`false`: the tools are now proven not to require a Bionic ABI, but their
device-level invocation is still unproven. No device, assembly or `.deb`
evidence was produced by this revision.

## Follow-up Termux package pin drift — 2026-12-02

The `build-deb` job failed repeatedly on `main` while the `validate` job
stayed green. The failing step is "Build once in a clean pinned Termux
container"; it aborts after roughly 30 seconds, long before any compilation,
because the bootstrap package installation fails:

    pkg install ... "rust-std-aarch64-linux-android=1.100.0-1"

The lock pinned the Android Rust standard library as `1.100.0-1`, but the
current Termux repository
(`https://packages-cf.termux.dev/apt/termux-main`, `stable`, `aarch64`)
publishes only `1.100.1` for `rust-std-aarch64-linux-android`, next to
`rust` `1.100.1`. The pin had been superseded between the lock update and
the run, and nothing in the repository noticed that before the package manager
did. The same drift affects the other pinned packages only in the sense that
their Termux revision suffixes changed; the checks compare binary versions and
therefore stayed valid.

The corrections applied in this revision:

- `ci/toolchain.lock.json` pins `rust_std_aarch64_linux_android` as
  `1.100.1`, matching the `rust` compiler pin `1.100.1`. The lock digest
  in `ci/toolchain-lock.sh` was updated to
  `9b76c4e995176e0461f5381dddc0f92c375d189b05b8c9795f8dfe9cdbe64f32`.
- `ci/toolchain-lock.sh` accepts both forms Termux uses for the Android Rust
  standard library: the plain upstream version (`1.100.1`) and the version
  with a Termux revision suffix (`1.100.0-1`).
- `ci/assemble-termux-runtime.sh` verifies before `pkg install` that every
  pinned Termux package is still the repository candidate (`apt-cache
  policy`) or at least still published (`apt-cache madison`). The check
  runs after `pkg update -y` and before the installation, uses the Bash-only
  lock reader because Python is not installed at that point, and names the
  available version in the error message instead of leaving an opaque package
  manager failure behind.
- `tests/ci/check-package-pin-preflight.sh` is a new functional test. It
  extracts the preflight helpers from the assembly script, runs them against a
  stand-in for `apt-cache` that emulates the Termux repository layout, and
  proves that current pins are accepted while stale pins fail closed.
- `tests/ci/check-pipeline-contract.sh` enforces the ordering contract
  `pkg update -y` → preflight → `pkg install` and the presence of the
  individual package checks.
- `tests/ci/check-toolchain-bootstrap.sh` carries the new expected Rust
  standard library version in both the expectations and the fixture.

Evidence for this revision:

- The complete CI validate job passes locally, including the new preflight
  test: 22 steps, no failures.
- A pin simulation against the real Termux index reproduced the failure: with
  the old pin exactly one drift was found (the Rust standard library), with
  the new pin no package drifted.

`release_ready` remains `false`. This revision produced no container build,
no `.deb` and no device evidence; it restores the build's ability to
install its pinned toolchain and makes the next drift fail closed with a
readable message.

## Follow-up Termux toolchain banner — 2026-12-02

With the package pin corrected, the Termux build reached the toolchain
verification and failed there. The check read the compiler version from a
fixed field of the banner:

    [[ "$(clang --version | awk 'NR==1 {print $3}')" == "$CLANG_VERSION" ]]

The published Termux package `clang 21.1.8-3` (aarch64) does
contain such a banner string as a constant in `libclang-cpp.so`:

    Android (13989888, +pgo, +bolt, +lto, +mlgo, based on r563880c) clang version 21.0.0 (https://android.googlesource.com/toolchain/llvm-project 5e96669f06077099aa41290cdb4c5e6fa0f59349)

Field 3 of that line is `+pgo,`, so a fixed field index cannot be trusted.

Correction, established by the container build of 2026-12-02: that string is
*not* the banner the Termux driver prints. The installed package prints
`clang version 21.1.8`, and the container run failed with

    ERROR: clang banner must report 21.0.0, got 21.1.8: clang version 21.1.8

so the AOSP base version `21.0.0` must not be used as the banner pin. The
original build died with `clang must be 21.1.8` roughly eighty seconds into
the container step, right after the package installation.

The corrections applied in this revision:

- `ci/assemble-termux-runtime.sh` extracts the version from the banner by
  pattern (`tool_banner_version`) instead of by field index, and fails
  closed when the banner contains no version at all.
- The installed compiler is now verified twice: the dpkg package version of
  `clang`, with the Termux revision suffix stripped, must equal the pinned
  package version, and the banner version must equal the separately pinned
  banner version.
- `ci/toolchain.lock.json` pins both values, `clang` as `21.1.8` and
  `clang_banner_version` as `21.1.8`, the value the published package
  prints. The lock digest in `ci/toolchain-lock.sh` is
  `3dd38ebb77cf116d4f67f3c3b74b8c3cf5cb940fa48c86b8f61c5982573a0905`.
- `tests/ci/check-toolchain-version-checks.sh` is a new test. It uses the
  banner printed by the published Termux clang package (`clang version
  21.1.8`) as its fixture, additionally covers the Android prefixed banner,
  proves that the legacy extraction yields `+pgo,` for that banner, and
  asserts that the pinned banner version equals the pinned package version.
- `tests/ci/check-pipeline-contract.sh` rejects any reintroduction of a
  fixed field index for the clang version and requires the package check.
- The build information now also records `clang_banner_version`.

Evidence for this revision:

- The complete CI validate job passes locally, including the new test:
  25 checks, no failures.
- The banner string was extracted from the `clang` package published by
  Termux for aarch64; its digest in the repository index is unchanged and the
  downloaded package is byte-identical to the indexed one.

`release_ready` remains `false`. This revision produced no container build,
no `.deb` and no device evidence. The build now fails later than before
and each remaining step has to be proven by a further CI run.

## Follow-up container image pull — 2026-12-02

With the toolchain banner corrected, the next run failed after ten seconds
instead of the previous eighty-nine. The failing step is still "Build once in
a clean pinned Termux container", but it now dies before the package
installation, which places the failure in the `docker run` itself.

Every repository-side cause was eliminated for that run:

- The toolchain lock digest on `main` matches the lock file byte for byte
  (`2eacd967…`), so the lock verification is not the cause.
- The pinned container image `termux/termux-docker:aarch64@sha256:45aedb5a…`
  is still published: the registry answers its manifest with HTTP 200, its
  configuration declares `architecture: arm64` and `os: linux`, and its
  config blob and both layer blobs are still retrievable with HTTP 200. The
  image was created on 2026-11-15 and is therefore unchanged.
- The `validate` job passed all 28 steps, including the new toolchain
  version test and the package pin preflight.

What remains is the anonymous registry pull on the shared runner, which is
the classic cause of a `docker run` that dies within seconds while the same
digest is pullable from any other address. The upstream tag `aarch64` has
meanwhile moved to a newer image (`sha256:eb5108b5…`, created 2026-11-29);
the pinned digest remains valid and is deliberately not moved, because the
build must stay on a fixed, verifiable image.

The corrections applied in this revision:

- The pinned image is pulled in its own step, with five attempts and an
  increasing backoff, so that a throttled pull does not abort the build.
- The digest of the pulled image is verified against the pinned digest
  before the first build starts. A tag-resolved image, a mirror that serves
  different bytes or a substituted image fails closed.
- The source tree contained a file named `to be committed:` with the help
  screen of `vi` in it, created when the commit message was edited in the
  terminal and the editor buffer was written to that name. It is removed,
  and the pipeline contract test now rejects any tracked path that contains
  whitespace or a colon, because such names break shell quoting.

Evidence for this revision:

- The complete CI validate job passes locally, including the new path rule,
  which reproduces against `main` and rejects the stray file.
- The registry state of the pinned image was verified from outside the
  runner: manifest, configuration and all three blobs are retrievable.

`release_ready` remains `false`. No container build, no `.deb` and no
device evidence were produced by this revision. The build has now failed at
three successive, independently identified places; each fix moved the failure
further into the build, and the next run has to prove the remaining stages.
