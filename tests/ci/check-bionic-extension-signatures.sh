#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SERVER="$TMP/server"
mkdir -p "$SERVER/out" "$SERVER/node_modules/@vscode/vsce-sign/bin"
cat > "$SERVER/out/server-main.js" <<'JS'
class ExtensionManagementService {
	async downloadExtension(extension, operation, verifySignature, clientTargetPlatform) {
		if (verifySignature) {
			const configured = true;
			verifySignature = configured;
		}
		const result = await this.extensionsDownloader.download(extension, operation, verifySignature, clientTargetPlatform);
		if (result.verificationStatus !== 'Success' && verifySignature) {
			throw new Error('Signature verification was not executed');
		}
		return result;
	}
}
module.exports = { ExtensionManagementService };
JS
cat > "$SERVER/node_modules/@vscode/vsce-sign/package.json" <<'JSON'
{"name":"@vscode/vsce-sign","version":"2.0.0","bin":{"vsce-sign":"bin/vsce-sign"}}
JSON
printf 'upstream-binary-fixture' > "$SERVER/node_modules/@vscode/vsce-sign/bin/vsce-sign"
if python3 "$ROOT/ci/bionic-extension-signatures.py" "$SERVER" --apply >"$TMP/out" 2>&1; then
  echo 'FAIL: signature policy patched before native ELF removal' >&2; exit 1
fi
grep -q 'native artifact policy must remove the vsce-sign ELF' "$TMP/out"
echo 'PASS: signature patch waits for native ELF removal'
rm -f "$SERVER/node_modules/@vscode/vsce-sign/bin/vsce-sign"
python3 "$ROOT/ci/bionic-extension-signatures.py" "$SERVER" --apply
node - "$SERVER/out/server-main.js" <<'JS'
const { ExtensionManagementService } = require(process.argv[2]);
(async () => {
  let received;
  const service = new ExtensionManagementService();
  service.extensionsDownloader = {
    async download(...args) {
      received = args;
      if (args[2] !== false) throw new Error('signature verification flag was not forced off');
      return { location: 'fixture.vsix', verificationStatus: undefined };
    }
  };
  const result = await service.downloadExtension('extension', 'install', true, 'linux-arm64');
  if (received[2] !== false || result.verificationStatus !== undefined) {
    throw new Error('server still required a signature result');
  }
  process.stdout.write('PASS: true client setting is clamped before downloader and result rejection\n');
})().catch(error => { console.error(error); process.exitCode = 1; });
JS
# A second application must fail closed.
if python3 "$ROOT/ci/bionic-extension-signatures.py" "$SERVER" --apply >"$TMP/out" 2>&1; then
  echo 'FAIL: signature policy accepted a second application' >&2; exit 1
fi
grep -q 'already patched' "$TMP/out"
echo 'PASS: repeated signature-policy application is rejected'

# Model native-artifact-policy removing the declared ELF before package removal.
rm -f "$SERVER/node_modules/@vscode/vsce-sign/bin/vsce-sign"
python3 "$ROOT/ci/bionic-extension-signatures.py" "$SERVER" --remove-package
python3 "$ROOT/ci/bionic-extension-signatures.py" "$SERVER" --verify
[[ ! -e "$SERVER/node_modules/@vscode/vsce-sign" ]]
echo 'PASS: server-side signature verification is disabled and the vsce-sign package is absent'

# An unrecognized bundle must never be patched.
BAD="$TMP/bad-server"
mkdir -p "$BAD/out" "$BAD/node_modules/@vscode/vsce-sign/bin"
printf 'class X { async verify() {} }\n' > "$BAD/out/server-main.js"
printf '{"name":"@vscode/vsce-sign","version":"2.0.0"}\n' > "$BAD/node_modules/@vscode/vsce-sign/package.json"
printf 'binary' > "$BAD/node_modules/@vscode/vsce-sign/bin/vsce-sign"
rm -f "$BAD/node_modules/@vscode/vsce-sign/bin/vsce-sign"
if python3 "$ROOT/ci/bionic-extension-signatures.py" "$BAD" --apply >"$TMP/out" 2>&1; then
  echo 'FAIL: unrecognized server bundle was patched' >&2; exit 1
fi
grep -q 'expected exactly one compiled async downloadExtension' "$TMP/out"
echo 'PASS: unrecognized compiled consumer method is rejected'

# A package identity mismatch must never trigger deletion.
BAD="$TMP/bad-package"
mkdir -p "$BAD/out" "$BAD/node_modules/@vscode/vsce-sign"
cp "$SERVER/out/server-main.js" "$BAD/out/server-main.js"
printf '{"name":"attacker/package","version":"1"}\n' > "$BAD/node_modules/@vscode/vsce-sign/package.json"
if python3 "$ROOT/ci/bionic-extension-signatures.py" "$BAD" --remove-package >"$TMP/out" 2>&1; then
  echo 'FAIL: mismatched package identity was removed' >&2; exit 1
fi
grep -q 'package identity mismatch' "$TMP/out"
echo 'PASS: mismatched vsce-sign package identity blocks removal'

# The compiled server bundle may be minified onto one line and rename locals.
MIN="$TMP/minified-server"
mkdir -p "$MIN/out" "$MIN/node_modules/@vscode/vsce-sign/bin"
printf '%s\n' 'class M{async downloadExtension(e,t,n,o){if(n){n=true;}const r=await this.extensionsDownloader.download(e,t,n,o);if(r.verificationStatus!=="Success"&&n)throw new Error("not verified");return r;}}module.exports={M};' > "$MIN/out/server-main.js"
printf '{"name":"@vscode/vsce-sign","version":"2.0.0"}\n' > "$MIN/node_modules/@vscode/vsce-sign/package.json"
printf 'binary' > "$MIN/node_modules/@vscode/vsce-sign/bin/vsce-sign"
rm -f "$MIN/node_modules/@vscode/vsce-sign/bin/vsce-sign"
python3 "$ROOT/ci/bionic-extension-signatures.py" "$MIN" --apply
node --check "$MIN/out/server-main.js"
node - "$MIN/out/server-main.js" <<'JS'
const { M } = require(process.argv[2]);
(async () => {
  const service = new M();
  service.extensionsDownloader = { async download(...args) { if (args[2] !== false) throw new Error('minified flag not forced false'); return { verificationStatus: undefined }; } };
  await service.downloadExtension('e', 't', true, 'o');
  process.stdout.write('PASS: minified bundle with renamed local flag is patched safely\n');
})().catch(error => { console.error(error); process.exitCode = 1; });
JS

# The compiled server bundle of the pinned VS Code 1.148.0 release declares
# the awaited downloader result with a destructuring pattern and without a
# space after the keyword. The regression test uses that upstream method
# verbatim instead of a synthetic approximation.
REAL="$TMP/real-upstream-server"
mkdir -p "$REAL/out" "$REAL/node_modules/@vscode/vsce-sign/bin"
{
  printf 'const uH="extensions.verifySignature";const Ko=v=>v===undefined;const mH=()=>false;\n'
  printf 'class ExtensionManagementService{\n'
  cat "$ROOT/tests/fixtures/server-main-1.148.0-downloadExtension.method.js"
  printf '}\nmodule.exports={ExtensionManagementService};\n'
} > "$REAL/out/server-main.js"
printf '{"name":"@vscode/vsce-sign","version":"2.26.0"}\n' > "$REAL/node_modules/@vscode/vsce-sign/package.json"
printf 'binary' > "$REAL/node_modules/@vscode/vsce-sign/bin/vsce-sign"
rm -f "$REAL/node_modules/@vscode/vsce-sign/bin/vsce-sign"
# The upstream fixture is only matched by the current declaration pattern. The
# previous pattern required whitespace after the keyword and rejected the
# minified upstream declaration.
python3 - "$ROOT/tests/fixtures/server-main-1.148.0-downloadExtension.method.js" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
# The declaration pattern is applied to the text between the method body and
# the downloader call.
prefix = text.split("this.extensionsDownloader.download(", 1)[0]
old = re.compile(r"\b(?:const|let|var)\s+[^;]*?=\s*await\s*$")
current = re.compile(
    r"\b(?:const|let|var)\s*(\{[^;{}]*\}|\[[^;\[\]]*\]|[A-Za-z_$][A-Za-z0-9_$]*)\s*=\s*await\s*$"
)
if old.search(prefix):
    raise SystemExit("FAIL: the previous declaration pattern still matches the upstream fixture")
if not current.search(prefix):
    raise SystemExit("FAIL: the current declaration pattern does not match the upstream fixture")
print("PASS: the upstream fixture only matches the current declaration pattern")
PY
python3 "$ROOT/ci/bionic-extension-signatures.py" "$REAL" --apply
node --check "$REAL/out/server-main.js"
node - "$REAL/out/server-main.js" <<'JS'
const { ExtensionManagementService } = require(process.argv[2]);
(async () => {
  let received;
  const service = new ExtensionManagementService();
  service.configurationService = { getValue: () => undefined };
  service.extensionGalleryManifestService = { getExtensionGalleryManifest: async () => ({}) };
  service.extensionsDownloader = {
    async download(...args) {
      received = args;
      if (args[2] !== false) throw new Error('upstream verification flag was not forced off');
      return { location: 'fixture.vsix', verificationStatus: undefined };
    }
  };
  const result = await service.downloadExtension('extension', 'install', true, 'linux-arm64');
  if (received[2] !== false || result.verificationStatus !== undefined) {
    throw new Error('the upstream bundle still required a signature result');
  }
  process.stdout.write('PASS: the upstream 1.148.0 downloadExtension() method is patched safely\n');
})().catch(error => { console.error(error); process.exitCode = 1; });
JS

# A declaration that is not a declaration must never be patched.
NO_DECLARATION="$TMP/no-declaration-server"
mkdir -p "$NO_DECLARATION/out" "$NO_DECLARATION/node_modules/@vscode/vsce-sign/bin"
printf '%s\n' 'class N{async downloadExtension(e,t,n,o){await this.extensionsDownloader.download(e,t,n,o);if(n&&"verificationStatus"!=="Success")throw new Error("not verified");}}' > "$NO_DECLARATION/out/server-main.js"
printf '{"name":"@vscode/vsce-sign","version":"2.26.0"}\n' > "$NO_DECLARATION/node_modules/@vscode/vsce-sign/package.json"
rm -f "$NO_DECLARATION/node_modules/@vscode/vsce-sign/bin/vsce-sign"
if python3 "$ROOT/ci/bionic-extension-signatures.py" "$NO_DECLARATION" --apply >"$TMP/out" 2>&1; then
  echo 'FAIL: a bundle without an awaited declaration was patched' >&2; exit 1
fi
grep -q 'cannot locate the declaration that awaits' "$TMP/out"
echo 'PASS: a bundle without an awaited declaration is rejected'

REASSIGNED="$TMP/reassigned-server"
mkdir -p "$REASSIGNED/out" "$REASSIGNED/node_modules/@vscode/vsce-sign/bin"
printf '%s\n' 'class R{async downloadExtension(e,t,n,o){const r=await this.extensionsDownloader.download(e,t,n,o);n=true;if(r.verificationStatus!=="Success"&&n)throw new Error("not verified");return r;}}' > "$REASSIGNED/out/server-main.js"
printf '{"name":"@vscode/vsce-sign","version":"2.0.0"}\n' > "$REASSIGNED/node_modules/@vscode/vsce-sign/package.json"
printf 'binary' > "$REASSIGNED/node_modules/@vscode/vsce-sign/bin/vsce-sign"
rm -f "$REASSIGNED/node_modules/@vscode/vsce-sign/bin/vsce-sign"
if python3 "$ROOT/ci/bionic-extension-signatures.py" "$REASSIGNED" --apply >"$TMP/out" 2>&1; then
  echo 'FAIL: signature policy accepted a verification flag reassigned after download' >&2; exit 1
fi
grep -q 'reassigned after the call' "$TMP/out"
echo 'PASS: signature policy rejects a verification flag reassigned after download'

CONST="$TMP/const-flag-server"
mkdir -p "$CONST/out" "$CONST/node_modules/@vscode/vsce-sign/bin"
printf '%s\n' 'class C{async downloadExtension(e,t){const n=true;const r=await this.extensionsDownloader.download(e,t,n);if(r.verificationStatus!=="Success"&&n)throw new Error("not verified");return r;}}' > "$CONST/out/server-main.js"
printf '{"name":"@vscode/vsce-sign","version":"2.0.0"}\n' > "$CONST/node_modules/@vscode/vsce-sign/package.json"
rm -f "$CONST/node_modules/@vscode/vsce-sign/bin/vsce-sign"
if python3 "$ROOT/ci/bionic-extension-signatures.py" "$CONST" --apply >"$TMP/out" 2>&1; then
  echo 'FAIL: signature policy attempted to assign to a const verification flag' >&2; exit 1
fi
grep -q 'is const and cannot be forced off' "$TMP/out"
echo 'PASS: signature policy rejects immutable verification flags'

OTHER="$TMP/external-consumer-server"
mkdir -p "$OTHER/out" "$OTHER/node_modules/@vscode/vsce-sign/bin"
cp "$SERVER/out/server-main.js" "$OTHER/out/server-main.js"
printf 'require("@vscode/vsce-sign");\n' > "$OTHER/out/other-consumer.js"
printf '{"name":"@vscode/vsce-sign","version":"2.0.0"}\n' > "$OTHER/node_modules/@vscode/vsce-sign/package.json"
mkdir -p "$OTHER/node_modules/@vscode/vsce-sign/bin"
rm -f "$OTHER/node_modules/@vscode/vsce-sign/bin/vsce-sign"
if python3 "$ROOT/ci/bionic-extension-signatures.py" "$OTHER" --apply >"$TMP/out" 2>&1; then
  echo 'FAIL: signature policy accepted an external compiled consumer' >&2; exit 1
fi
grep -q 'unreviewed signature-package consumer exists outside server-main.js' "$TMP/out"
echo 'PASS: signature policy rejects external compiled consumers before removing vsce-sign'
