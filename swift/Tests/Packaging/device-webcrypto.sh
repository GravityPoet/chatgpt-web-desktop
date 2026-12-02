#!/bin/bash
set -euo pipefail

# On a supported Mac, exercise the actual native credential/delegate across two
# ad-hoc signatures. Synthetic data, a fresh HOME and an intercepted HTTPS origin
# only. No signing identity, Keychain CLI, network, account or real app restart.
root="$(cd "$(dirname "$0")/../.." && pwd)"
fixture="$(mktemp -d "${TMPDIR:-/tmp}/swift-device-webcrypto.XXXXXX")"
chmod 700 "$fixture"
mkdir -m 700 "$fixture/home" "$fixture/a" "$fixture/b"
id="$(/usr/bin/uuidgen)"
other="$(/usr/bin/uuidgen)"
printf 'fixture=%s\n' "$fixture"
for build in a b; do
  exe="$fixture/$build/DeviceCryptoFixture"
  /usr/bin/swiftc -O -parse-as-library -D "BUILD_$build" \
    "$root/Sources/ChatGPTSwiftWeb/DeviceWebCrypto.swift" "$root/Tests/Packaging/DeviceCryptoFixture.swift" -o "$exe"
  /usr/bin/codesign --force --sign - --identifier local.synthetic.device-crypto "$exe"
  /usr/bin/codesign --verify --strict "$exe"
done
hash() { /usr/bin/codesign -dv --verbose=4 "$1" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p'; }
a="$(hash "$fixture/a/DeviceCryptoFixture")"; b="$(hash "$fixture/b/DeviceCryptoFixture")"
[[ -n "$a" && -n "$b" && "$a" != "$b" ]]
run() {
  CFFIXED_USER_HOME="$fixture/home" HOME="$fixture/home" "$fixture/$1/DeviceCryptoFixture" "$2" "$fixture/${4:-first}.json" "${3:-$id}"
}
run a write
run a read
run a empty "$other"
run a write "$other" second
run b read
run b read "$other" second
run b read
run b wrong-key "$id" second
run b read
echo 'PASS: two independent keys/stores, cross-build decryption and cookies, wrong key rejected, original still readable'
