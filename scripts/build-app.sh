#!/usr/bin/env bash
# Builds Vision.app from the Swift package: release binary, Info.plist, icon, code signature.
set -euo pipefail
cd "$(dirname "$0")/.."

# Prefer Xcode's toolchain: some Command Line Tools releases ship without the SwiftUI
# macro plugin (@State fails with "plugin for module 'SwiftUIMacros' not found").
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Vision"
APP="Vision.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Vision"
cp Info.plist "$APP/Contents/Info.plist"

ICONSET="$(mktemp -d)/AppIcon.iconset"
"$BIN" --render-icon "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# A stable identity keeps the Local Network permission across rebuilds; ad-hoc signing changes
# the app's identity on every build. Keychain is stricter: for a certificate without an Apple
# team it trusts one exact build, so it asks for the login password again after a code change.
# Set SIGN_IDENTITY to an "Apple Development" certificate to avoid that.
# "Zone Dev" is the self-signed certificate already used for Zone.
IDENTITY="${SIGN_IDENTITY:-Zone Dev}"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
    codesign --force --sign "$IDENTITY" "$APP"
else
    echo "warning: signing identity '$IDENTITY' not found, signing ad-hoc (permissions reset on each build)" >&2
    codesign --force --sign - "$APP"
fi
echo "Built $APP"
