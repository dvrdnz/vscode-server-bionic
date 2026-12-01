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
