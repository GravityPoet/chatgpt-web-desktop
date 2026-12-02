#!/bin/bash
set -euo pipefail

# Read only the signatures on the bundles. Do not query the user's WebCrypto item.
mode="${1:-}"
bundle_id="${2:-}"
installed="${3:-}"
candidate="${4:-}"
case "$mode:$#" in
  identity:3|check:4|require-continuity:4) ;;
  *) echo 'usage: local-upgrade-signing.sh identity BUNDLE_ID INSTALLED | {check|require-continuity} BUNDLE_ID INSTALLED CANDIDATE' >&2; exit 2 ;;
esac
[[ "$bundle_id" =~ ^[A-Za-z0-9._-]+$ ]] || exit 2

developer_id='anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
verify_id() { /usr/bin/codesign --verify --strict "-R=identifier \"$bundle_id\"" "$1"; }
is_developer_id() { /usr/bin/codesign --verify --strict "-R=$developer_id" "$1" >/dev/null 2>&1; }
field() { /usr/bin/awk -v prefix="$1" 'index($0, prefix) == 1 && !found { print substr($0, length(prefix)+1); found=1 }'; }

verify_id "$installed"
old="$(/usr/bin/codesign -d --verbose=4 -r- "$installed" 2>&1)"
stable=0
if is_developer_id "$installed"; then stable=1; fi
if [[ "$mode" == identity ]]; then
  leaf="$(field 'Authority=' <<< "$old")"
  if [[ "$stable" == 1 ]]; then
    [[ "$leaf" == 'Developer ID Application: '* ]] || { echo '无法确定已安装的 Developer ID 签名身份，未选择自签名。' >&2; exit 1; }
    printf '%s\n' "$leaf"
  elif [[ -n "$leaf" ]]; then
    # Do not silently mint a new self-signed identity when the old one is
    # missing. This is the PUBLIC leaf in the signed bundle, not a Keychain item.
    cert_dir="$(mktemp -d "${TMPDIR:-/tmp}/swift-signing-leaf.XXXXXX")"
    trap '/bin/rm -r "$cert_dir"' EXIT
    /usr/bin/codesign -d "--extract-certificates=$cert_dir/leaf" "$installed" 2>/dev/null
    fingerprint="$(/usr/bin/shasum -a 1 "$cert_dir/leaf0" | /usr/bin/awk '{ print $1 }')"
    [[ "$fingerprint" =~ ^[0-9A-Fa-f]{40}$ ]] || exit 1
    printf '%s\n' "$fingerprint"
  fi
  exit 0
fi

verify_id "$candidate"
new="$(/usr/bin/codesign -d --verbose=4 "$candidate" 2>&1)"
old_hash="$(field 'CDHash=' <<< "$old")"
new_hash="$(field 'CDHash=' <<< "$new")"
requirement="$(field 'designated => ' <<< "$old")"
[[ -n "$old_hash" && -n "$new_hash" ]] || { echo '无法比较签名哈希，未替换 App。' >&2; exit 1; }

if [[ "$stable" == 1 ]]; then
  team="$(field 'TeamIdentifier=' <<< "$old")"
  if [[ -z "$team" || "$team" == 'not set' || -z "$requirement" || "$team" != "$(field 'TeamIdentifier=' <<< "$new")" ]] ||
      ! is_developer_id "$candidate" || ! /usr/bin/codesign --verify --strict "-R=$requirement" "$candidate"; then
    echo '新构建不满足已安装 App 的 Developer ID 团队和指定签名要求。旧 App 未替换；请使用原团队的证书。' >&2
    exit 1
  fi
elif [[ "$old_hash" == "$new_hash" && -n "$requirement" ]] && /usr/bin/codesign --verify --strict "-R=$requirement" "$candidate"; then
  exit 0
elif [[ "$mode" == require-continuity ]]; then
  echo '无法确认此次签名延续现有钥匙串授权。保留旧 App；不能保证 WebCrypto 无需重新授权。' >&2
  exit 1
else
  echo '提示：未确认新构建延续现有钥匙串授权。对于自签名，签名哈希变化后即使证书名称不变，macOS 仍可能重新询问 WebCrypto 授权。' >&2
fi
