#!/bin/bash
set -euo pipefail

# Optional, read-only acceptance on two actual self-signed builds of the same
# app. The Developer ID pair may be signed binaries or bundles; never run them.
if [[ $# != 3 && $# != 6 ]]; then
  echo 'usage: upgrade-signing.sh ID OLD_SELF_SIGNED NEW_SELF_SIGNED [ID SIGNED_A OTHER_TEAM_SAME_ID]' >&2
  exit 2
fi
guard="$(cd "$(dirname "$0")/../../packaging" && pwd)/local-upgrade-signing.sh"
run() { /bin/bash "$guard" "$@"; }
reject() {
  local message="$1" output
  shift
  if output="$(run "$@" 2>&1)"; then echo "expected rejection: $1" >&2; return 1; fi
  [[ "$output" == *"$message"* ]] || { echo "unexpected rejection: $output" >&2; return 1; }
}

fingerprint="$(run identity "$1" "$2")"
[[ "$fingerprint" =~ ^[0-9A-Fa-f]{40}$ ]]
/usr/bin/codesign --verify --strict "-R=certificate leaf = H\"$fingerprint\"" "$2"
run require-continuity "$1" "$2" "$2"
reject '保留旧 App' require-continuity "$1" "$2" "$3"
warning="$(run check "$1" "$2" "$3" 2>&1)"
[[ "$warning" == *'仍可能重新询问'* ]]
if run check 'invalid.fixture.identifier' "$2" "$3" >/dev/null 2>&1; then exit 1; fi
echo 'PASS: self-signed identity, unchanged build, changed build, warning and wrong product'

if [[ $# == 6 ]]; then
  identity="$(run identity "$4" "$5")"
  [[ "$identity" == 'Developer ID Application: '* ]]
  run require-continuity "$4" "$5" "$5"
  reject '旧 App 未替换' check "$4" "$5" "$6"
  echo 'PASS: Developer ID identity reuse and rejection of a different team with the same product ID'
fi
