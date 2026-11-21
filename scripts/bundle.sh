#!/usr/bin/env bash
# Builds a release binary and wraps it in forkhand.app (ad-hoc signed).
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
BIN="$(swift build -c release --show-bin-path)/forkhand"
APP="dist/forkhand.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/forkhand"
# The icon is rendered by scripts/make-icon.swift into assets/icon (see there for the commands).
cp assets/icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>forkhand</string>
  <key>CFBundleDisplayName</key><string>forkhand</string>
  <key>CFBundleIdentifier</key><string>co.architect.forkhand</string>
  <key>CFBundleExecutable</key><string>forkhand</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
# A stable signing identity keeps Keychain "Always Allow" across rebuilds; ad-hoc ("-") is a new identity every build.
# Use the local identity when it exists (it is created once in Keychain Access), otherwise fall back to ad-hoc.
# "Better Git Local Signing" is the old name of the same identity, still honoured.
if [ -z "${BG_SIGN_IDENTITY:-}" ]; then
  for name in "forkhand Local Signing" "Better Git Local Signing"; do
    if security find-identity -v -p codesigning | grep -q "$name"; then BG_SIGN_IDENTITY="$name"; break; fi
  done
fi
codesign --force --sign "${BG_SIGN_IDENTITY:--}" "$APP"
echo "Built $APP"
