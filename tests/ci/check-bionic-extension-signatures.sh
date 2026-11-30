#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SERVER="$TMP/server"
mkdir -p "$SERVER/out/vs/platform/extensionManagement/node" \
  "$SERVER/out/vs/workbench/contrib/extensions/browser" \
  "$SERVER/node_modules/@vscode/vsce-sign/bin"
cat > "$SERVER/out/vs/platform/extensionManagement/node/extensionSignatureVerificationService.js" <<'JS'
class ExtensionSignatureVerificationService {
	async verify(extensionId, version, vsixFilePath, signatureArchiveFilePath, clientTargetPlatform) {
		let module;
		module = await this.vsceSign();
		const result = await module.verify(vsixFilePath, signatureArchiveFilePath, false);
		return { code: result.code };
	}
}
JS
cat > "$SERVER/out/vs/workbench/contrib/extensions/browser/extensions.contribution.js" <<'JS'
const schema = {
	[extensionManagement_1.VerifyExtensionSignatureConfigKey]: {
		type: 'boolean',
		description: 'Verify signatures before install',
		default: true,
		scope: configurationRegistry_1.ConfigurationScope.APPLICATION,
		included: platform_1.isNative
	}
};
JS
cat > "$SERVER/node_modules/@vscode/vsce-sign/package.json" <<'JSON'
{"name":"@vscode/vsce-sign","version":"2.0.0","bin":{"vsce-sign":"bin/vsce-sign"}}
JSON
printf 'upstream-binary-fixture' > "$SERVER/node_modules/@vscode/vsce-sign/bin/vsce-sign"
python3 "$ROOT/ci/bionic-extension-signatures.py" "$SERVER" --apply
grep -Fq 'return void 0; // BIONIC: extension signature verification is disabled' \
  "$SERVER/out/vs/platform/extensionManagement/node/extensionSignatureVerificationService.js"
grep -Fq 'default: false /* BIONIC: signature verification is not required */' \
  "$SERVER/out/vs/workbench/contrib/extensions/browser/extensions.contribution.js"
# Model native-artifact-policy removing the declared ELF before package removal.
rm "$SERVER/node_modules/@vscode/vsce-sign/bin/vsce-sign"
python3 "$ROOT/ci/bionic-extension-signatures.py" "$SERVER" --remove-package
python3 "$ROOT/ci/bionic-extension-signatures.py" "$SERVER" --verify
[[ ! -e "$SERVER/node_modules/@vscode/vsce-sign" ]]
echo 'PASS: Bionic signature verification is disabled and the vsce-sign package is absent'

# A package identity mismatch must never trigger deletion.
BAD="$TMP/bad-server"
cp -a "$SERVER" "$BAD"
mkdir -p "$BAD/node_modules/@vscode/vsce-sign"
printf '{"name":"attacker/package","version":"1"}\n' > "$BAD/node_modules/@vscode/vsce-sign/package.json"
if python3 "$ROOT/ci/bionic-extension-signatures.py" "$BAD" --remove-package >"$TMP/out" 2>&1; then
  echo 'FAIL: mismatched package identity was removed' >&2; exit 1
fi
grep -q 'package identity mismatch' "$TMP/out"
echo 'PASS: mismatched vsce-sign package identity blocks removal'
