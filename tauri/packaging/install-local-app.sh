#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="ChatGPT Rust"
BUILT_APP="$ROOT/src-tauri/target/release/bundle/macos/$APP_NAME.app"
INSTALL_APP="/Applications/$APP_NAME.app"
GENERATED_APP="$ROOT/dist/$APP_NAME.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
SIGN_IDENTITY="${CHATGPT_RUST_CODESIGN_IDENTITY:-}"

remove_generated_app() {
  if [[ -d "$GENERATED_APP" ]]; then
    "$LSREGISTER" -u "$GENERATED_APP" >/dev/null 2>&1 || true
    rm -rf "$GENERATED_APP"
  fi
}

cd "$ROOT"
remove_generated_app
npm run build:app

if [[ -z "$SIGN_IDENTITY" ]]; then
  SIGN_IDENTITY="$("$ROOT/packaging/ensure-local-codesign-cert.sh")"
fi

/usr/bin/osascript -e "tell application \"$APP_NAME\" to quit" >/dev/null 2>&1 || true
/bin/sleep 1
/usr/bin/ditto "$BUILT_APP" "$INSTALL_APP"
# The Tauri bundle is a build input, not a second installed product. Keeping it
# under the repository makes Spotlight/LaunchServices report two apps with the
# same bundle ID and fails the shared macOS uniqueness gate.
"$LSREGISTER" -u "$BUILT_APP" >/dev/null 2>&1 || true
rm -rf "$BUILT_APP"
/usr/bin/codesign --force --deep --sign "$SIGN_IDENTITY" "$INSTALL_APP"
/usr/bin/codesign --verify --deep --strict "$INSTALL_APP"
remove_generated_app
/usr/bin/open -a "$APP_NAME"

printf '%s\n' "$INSTALL_APP"
