#!/usr/bin/env bash
# Builds a release binary and wraps it in BetterGit.app (ad-hoc signed).
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
BIN="$(swift build -c release --show-bin-path)/BetterGit"
APP="dist/BetterGit.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/BetterGit"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Better Git</string>
  <key>CFBundleDisplayName</key><string>Better Git</string>
  <key>CFBundleIdentifier</key><string>co.architect.bettergit</string>
  <key>CFBundleExecutable</key><string>BetterGit</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
# A stable signing identity keeps Keychain "Always Allow" across rebuilds; ad-hoc ("-") is a new identity every build.
# Use the local identity when it exists (see README: it is created once), otherwise fall back to ad-hoc.
if [ -z "${BG_SIGN_IDENTITY:-}" ] && security find-identity -v -p codesigning | grep -q "Better Git Local Signing"; then
  BG_SIGN_IDENTITY="Better Git Local Signing"
fi
codesign --force --sign "${BG_SIGN_IDENTITY:--}" "$APP"
echo "Built $APP"
