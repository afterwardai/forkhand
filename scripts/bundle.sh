#!/usr/bin/env bash
# Builds a release binary and wraps it in dist/forkhand.app.
#
#   scripts/bundle.sh                 local build, ad-hoc or local-identity signed
#   DEVELOPER_ID_IDENTITY="Developer ID Application: Name (TEAMID)" scripts/bundle.sh
#                                     signed for distribution (hardened runtime + timestamp); scripts/release.sh does the rest
#
# Environment (all optional):
#   VERSION, BUILD           marketing version (default 0.1.0) and build number (default 1). Sparkle compares BUILD, so it must only go up.
#   SPARKLE_FEED_URL         where the appcast lives; with SPARKLE_PUBLIC_KEY it turns "Check for Updates" on
#   SPARKLE_PUBLIC_KEY       the base64 EdDSA public key from Sparkle's generate_keys
#   DEVELOPER_ID_IDENTITY    a Developer ID Application identity; switches on the hardened runtime and a secure timestamp
#   BG_SIGN_IDENTITY         any other signing identity (a local one keeps Keychain "Always Allow" across rebuilds)
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-0.1.0}"
BUILD="${BUILD:-1}"

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
APP="dist/forkhand.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN_DIR/forkhand" "$APP/Contents/MacOS/forkhand"
# The icon is rendered by scripts/make-icon.swift into assets/icon (see there for the commands).
cp assets/icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Sparkle ships as a framework next to the binary. SwiftPM leaves a copy beside the product; fall back to its artifact folder.
SPARKLE="$BIN_DIR/Sparkle.framework"
[ -d "$SPARKLE" ] || SPARKLE="$(find .build/artifacts -type d -name Sparkle.framework -path '*macos-arm64_x86_64*' | head -1)"
[ -d "$SPARKLE" ] || { echo "Sparkle.framework not found; run swift build first" >&2; exit 1; }
ditto "$SPARKLE" "$APP/Contents/Frameworks/Sparkle.framework"

UPDATE_KEYS=""
if [ -n "${SPARKLE_FEED_URL:-}" ] && [ -n "${SPARKLE_PUBLIC_KEY:-}" ]; then
  UPDATE_KEYS="  <key>SUFeedURL</key><string>${SPARKLE_FEED_URL}</string>
  <key>SUPublicEDKey</key><string>${SPARKLE_PUBLIC_KEY}</string>
  <key>SUEnableAutomaticChecks</key><true/>"
fi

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
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
${UPDATE_KEYS}
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# Signing. A Developer ID build needs the hardened runtime and a secure timestamp or notarization refuses it.
# A stable local identity keeps Keychain "Always Allow" across rebuilds; ad-hoc ("-") is a new identity every build.
# "Better Git Local Signing" is the old name of the same local identity, still honoured.
SIGN_ARGS=(--force)
if [ -n "${DEVELOPER_ID_IDENTITY:-}" ]; then
  IDENTITY="$DEVELOPER_ID_IDENTITY"; SIGN_ARGS+=(--options runtime --timestamp)
else
  IDENTITY="${BG_SIGN_IDENTITY:-}"
  if [ -z "$IDENTITY" ]; then
    for name in "forkhand Local Signing" "Better Git Local Signing"; do
      if security find-identity -v -p codesigning | grep -q "$name"; then IDENTITY="$name"; break; fi
    done
  fi
fi
IDENTITY="${IDENTITY:--}"

# Inside out, never --deep: Sparkle's helpers first, then the framework, then the app.
F="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
for part in "$F/XPCServices/Installer.xpc" "$F/XPCServices/Downloader.xpc" "$F/Autoupdate" "$F/Updater.app"; do
  [ -e "$part" ] && codesign "${SIGN_ARGS[@]}" --sign "$IDENTITY" "$part"
done
codesign "${SIGN_ARGS[@]}" --sign "$IDENTITY" "$APP/Contents/Frameworks/Sparkle.framework"
codesign "${SIGN_ARGS[@]}" --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP ($VERSION, build $BUILD, signed as ${IDENTITY/#-/ad-hoc})"
