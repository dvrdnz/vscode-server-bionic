# Bionic / vscode-server-bionic — forensic reconstruction

Date: 2026-12-01

Repository: `dvrdnz/vscode-server-bionic`

Target: VS Code Server 1.148.0, commit `661626d0e72f97806550790a98fb87116c9db825`, Android/Termux AArch64.

## Scope and evidence rules

This reconstruction uses the project files in the audited source snapshot, the
uploaded Termux diagnostics, the retained patch artifacts, user-reported GitHub
Actions results, and available conversation history. It separates confirmed
user actions, assistant proposals, observed failures, and technical inference.
It does not claim access to the user's live Termux filesystem or to GitHub data
not supplied in the conversation. Exact local command history is not available
for every operation; missing commands are not reconstructed by guesswork.

The audited input snapshot was:

- File: `bionic-model3-fullscope-repaired-candidate-20261201-audited.tar(1).gz`
- SHA-256: `4a58b6396ed4d866a45eca24f56793067e5df49e72e8dc0ae015e181bcf93a04`
- Tar entries: 115; regular files after extraction: 94; source/documentation lines: 8,638.
- No `.git`, no symlinks, no absolute paths or `..` traversal entries.

## Chronology

### 2026-11-27 — initial objective and first Remote-SSH attempt

- User objective: use the actual Termux environment as a VS Code remote shell
  and workspace, without proot and not merely an SSH terminal. The connection
  form recorded was `ssh -p 8022 uid@ip`.
- Target identified as VS Code Stable 1.148.0, commit
  `661626d0e72f97806550790a98fb87116c9db825`.
- The official Linux server binary expected the glibc interpreter
  `/lib/ld-linux-aarch64.so.1` and glibc symbols through `GLIBC_2.28`; that
  runtime is not native to Android/Termux Bionic.
- The original first Remote-SSH error text is not preserved in the available
  history. No successful first connection is established by that initial
  exchange.
- Assistant proposed Remote-SSH trace settings (`logLevel: trace`, show login
  terminal, disable local/exec server) as diagnostics. These are proposals;
  the available record does not prove each setting was applied.

### 2026-11-28 — device diagnostics and native incompatibilities

- The retained diagnostics file was captured at 2026-11-28 00:09:48 CET. It
  identifies the server path under `$HOME/.vscode-server/bin/661626...`, Node
  `v26.4.0`, and platform `android/arm64`.
- The native inventory showed Linux AArch64 `.node` files linked against glibc:
  `@microsoft/copilot-sdk-linux-arm64/runtime.node`,
  `@parcel/watcher/build/Release/watcher.node`,
  `@vscode/native-watchdog/build/Release/watchdog.node`,
  `@vscode/spdlog/build/Release/spdlog.node`,
  `@vscode/sqlite3/build/Release/vscode-sqlite3.node`,
  `node-pty/build/Release/pty.node`, and `vsda/build/Release/vsda.node`.
  The recorded `DT_NEEDED` entries include `libc.so.6` and/or
  `ld-linux-aarch64.so.1`; these are not valid Termux/Bionic runtime
  dependencies. The inventory also included the Windows-only
  `@vscode/deviceid/build/Release/windows.node` and the Copilot SDK runtime.
- The diagnostics include the DeviceID platform checks and package/build
  metadata for spdlog, node-pty, Parcel watcher, native-watchdog, sqlite3,
  kerberos, vsda, and the Copilot SDK. They are historical diagnostics, not a
  current packaged-build test.
- At 21:01–21:03 UTC, user supplied process information: file watcher PID
  `13520`, extension host `13489`, server-main `16540`, PTY host `16674`, and
  agent host `16985`. `remoteagent.log` recorded:
  `Inotify limit reached (ENOSPC)` for `/data/data/com.termux/files/home`.
- The user's read-only inotify probe reported zero visible inotify FDs for PID
  13520; `/proc/sys/fs/inotify` was unreadable and `cat` was unavailable in the
  then-installed Termux packages. This did not prove the exact kernel limit or
  its enforcement mechanism. Assistant advised against changing kernel limits.

### 2026-11-29 — repository implementation, bad patch path, and CI failures

- The local repository path was reported as
  `/data/data/com.termux/files/home/DVRDNZ/vscode-server-bionic`. Git was
  reported as 2.56.0 with user identity `dvrdnz`; an unrelated
  `vscode-remote-test` directory was not a Git repository.
- The Actions history also included the initial architecture commit
  `c29d809` and Node.js 24 update commit `d0f4796`; metadata validation for
  both was reported successful. The available record lists 21 Actions runs at
  one point, all on `main` and attributed to `dvrdnz`.
- Assistant generated `vscode-server-bionic-solution.zip` and a patch. The ZIP
  SHA-256 reported at the time was
  `95628d61972fc321cc2c9707d2bed1ff095ef8ad3ca4b036799fcdd337acd1ab`.
- The first patch contained invalid `mnt/data/...` paths. User's patch check
  failed. Assistant explicitly admitted the path defect and generated
  `vscode-server-bionic-solution.fixed.patch`, SHA-256
  `7aa9caa06e66ce1560bb8545824a32ceafc84fead3c90b71bb98ae5f0082896e`.
- User then reported applying the fixed patch. The resulting status contained
  seven modified files plus pre-existing/untracked `native/vsda-re/` research
  files and tests. A subsequent test failed because `mktemp` attempted to use
  `/tmp`, which was not writable in that Termux context. Assistant acknowledged
  multiple `/tmp` assumptions, including in the assembly and path-guard code.
- A later hardening patch changed six files. Its negative path tests exposed
  that `/usr/local/vscode-build`, `/root/tmp-build`, and `/etc/vscode-build`
  were accepted by an earlier guard. The assistant reported the defect; this
  is evidence of an inadequate earlier path-guard test, not evidence that the
  full build had run.
- In a development copy, the user reported Node 24.22.3 and ICU 79.1 working
  with the Termux library path, five ARM64 native addons inventoried, and the
  remote server/terminal/editor path operating. Later project summaries also
  record a successful PTY smoke test and live watching in a smaller workspace.
  This is historical development-copy evidence, not proof for the current
  package candidate or the large-home watcher case.
- User-confirmed commits on `main` include `d0f4796` and `359734a`; commit
  `359734a` was pushed by the user. At one recorded point local `main` was
  `aa98cb2` ahead by one commit; the available history does not prove that
  `aa98cb2` was pushed.
- User supplied the Actions sequence below. Metadata/patch validation jobs
  commonly passed while the AArch64 Termux build failed:

| Build | Actions run ID | Commit | Recorded result |
|---|---:|---|---|
| 1 | `46245555998` | `2ac56f9` | Termux build failed; initial package build |
| 2 | `46246448491` | `359734a` | Termux build failed; OpenSSL/toolchain pins |
| 3 | `46247188315` | `c0dcad6` | Termux build failed; patch hashes |
| 4 | `46248043870` | `06b8310` | Termux build failed; addon-lock parser |
| 5 | `46252094330` | `761b459` | `@vscode/spdlog` failed because `spdlog/spdlog.h` was missing; the checkout lacked its vendored submodule |
| 6 | `46297817452` | `74e745f` | Termux build failed; detailed error is not preserved in the available record |
| 7 | `46301895615` | `9c8e8b8` | `TERMUX_IMAGE must identify the pinned build container` |
| 8 | `46308821738` | `38e4146` | `TMPDIR contains source tree: /data/data/com.termux/files/usr/tmp` |

- For the eight builds, corresponding metadata and patch-test runs were
  reported as successful. The recorded IDs include `46245555953`,
  `46246448495`, `46247188353`, `46248043914`, `46252094453`,
  `46297817532`, `46297817554`, `46301895457`, `46301895432`,
  `46308821672`, and `46308821733`. The available record does not map every
  listed validation run unambiguously to a workflow title.
- For commit `38e41466ba24ff23c93dd086d6673a60aa8d144e`, user reported staging
  ten files with 95 insertions and 11 deletions; `native/vsda-re/` remained
  untracked. User supplied the failed build run `46308821738`, successful patch
  run `46308821733`, and metadata run `46308821672`.
- Assistant repeatedly proposed path-guard/workflow changes around `TMPDIR`,
  source placement, and `TERMUX_IMAGE`. A prior explanation attributed the
  `TMPDIR` failure to copying source under `$PREFIX/tmp`; the supplied failure
  indeed names that directory, but the later audited candidate's own path
  guard and workflow need to be evaluated together rather than treating that
  explanation as a proven complete cause.

### 2026-12-01 — audited candidate and current Git preflight failure

- User overlaid the repaired candidate into the local checkout and ran the
  preflight suite. User-reported results: Git whitespace check PASS; seven
  manifests validated; native artifact policy validated 25 unique entries;
  17 Python tests passed; watcher Node test passed; all 13 shell contract
  suites passed individually. No native build, `.deb` assembly, or device test
  was performed by those preflight checks.
- The latest supplied Actions log shows the pinned Termux AArch64 image pulled
  successfully. Termux bootstrap second stage completed successfully. Its
  postinst list included `coreutils`, `less`, `nano`, `termux-exec`, and
  `util-linux`; it did not include `git`.
- The assembly entrypoint then failed with:
  `ERROR: assembly requires a Git checkout`.
- Exact source cause: `ci/assemble-termux-runtime.sh` executed
  `git -C "$ROOT" rev-parse --is-inside-work-tree` at line 6, before its later
  `pkg install` command installed `git`. The check collapsed every Git failure
  into the generic “requires a Git checkout” message. The observed bootstrap
  package list and source ordering establish that Git was not yet installed;
  the failure was therefore a tool-availability/order defect, not proof that
  GitHub Actions had omitted `.git`.
- `cp -a /workspace/.` would copy dotfiles, including `.git` if present; the
  earlier claim that this copy necessarily omitted Git metadata was not
  substantiated. The new workflow no longer copies the checkout into the
  Termux prefix. It mounts `/workspace` read-only and runs the assembly there.
- The corrected design resolves the full source commit SHA and timestamp on
  the GitHub runner after rejecting a dirty worktree. It passes
  `BIONIC_SOURCE_COMMIT`, `BIONIC_SOURCE_WORKTREE_CLEAN=true`, and
  `SOURCE_DATE_EPOCH` to the Termux container. The assembly validates these
  values without requiring Git during bootstrap. Local execution without
  externally supplied provenance still requires a real clean Git checkout.

## Assistant-attributable errors established by the available record

1. Generated a patch with invalid `mnt/data/...` paths; the user encountered
   the failure. A corrected patch was then generated.
2. Introduced or supplied path-guard/test assumptions that attempted to use
   `/tmp` in Termux; the user encountered a permission failure. The assistant
   acknowledged the assumption.
3. An earlier path guard accepted unsafe system paths in negative tests; the
   assistant's own hardening test exposed that weakness.
4. Repeated CI fixes were proposed without a complete end-to-end execution of
   the pinned AArch64 assembly. The sequence of failed runs demonstrates that
   metadata and patch tests were insufficient to establish pipeline validity.
5. The previous diagnosis of the `TMPDIR` failure over-focused on the path
   layout and was not a complete forensic account of the whole pipeline.
6. The current generic Git precondition was placed before installation of the
   Git package. The current Actions log proves this blocked the build before
   source extraction or native compilation. The previous response incorrectly
   suggested the copied checkout had lost `.git`; the bootstrap log instead
   points to the missing `git` executable at that stage.
7. Some earlier status summaries described source-level safeguards as if they
   were broader completion. The actual release gates remained false, and no
   current-candidate package/device proof existed.

No evidence in the retained records establishes intentional sabotage. The
records do establish repeated assistant-generated implementation and
verification errors, and user-executed pushes that triggered failed CI runs.
The current source tarball contains no Git object database, and no complete
local `.git` history export was supplied for this reconstruction. Therefore
the exact author of every line, all intermediate local file writes, and every
unreported push cannot be established from the available evidence.

## Current source correction

- Added `ci/source-provenance.sh`.
- Assembly resolves `SOURCE_COMMIT` through that helper before package
  bootstrap. A supplied identity must be a full 40-character SHA and must carry
  the explicit clean-worktree assertion. The local fallback requires Git and a
  clean checkout.
- Workflow checks the host checkout is clean, derives commit and timestamp,
  passes them into both independent Termux builds, and invokes the assembly
  directly from `/workspace`.
- `SOURCE_DATE_EPOCH` is validated as a non-negative integer.
- Added `tests/ci/check-source-provenance.sh` and extended the pipeline contract
  test to cover the source identity hand-off and direct read-only mount.
- Updated the build documentation and regression tracker (BIONIC-018 and
  BIONIC-027).

## Evidence status after source correction

- Source-provenance test: PASS.
- Pipeline-contract test: PASS.
- Manifest validation and Python tests: PASS on the unmodified candidate
  baseline before the provenance correction; they must be rerun on this exact
  rebuilt tree.
- The remaining shell, syntax, YAML, and packaging contract checks must also
  pass on this exact rebuilt tree before the archive is considered internally
  consistent.
- No Termux AArch64 assembly, native addon compilation, `.deb`, two-build
  reproducibility comparison, Android install/remove, Remote-SSH, Kerberos
  Negotiate, or large-workspace watcher device test has been performed for
  this correction.
