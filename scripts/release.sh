#!/usr/bin/env bash
# Builds, signs, notarizes and packages forkhand for people outside this Mac.
#
#   DEVELOPER_ID_IDENTITY="Developer ID Application: Name (TEAMID)" \
#   NOTARY_PROFILE=forkhand-notary \
#   VERSION=0.2.0 BUILD=2 scripts/release.sh
#
# Output in dist/: forkhand-<VERSION>.dmg (stapled, for people), forkhand-<VERSION>.zip (stapled, for Sparkle) and, when
# SPARKLE_PRIVATE_KEY_FILE is set, appcast-item.xml to paste into (or have CI merge into) appcast.xml.
#
# Needs: DEVELOPER_ID_IDENTITY, and one way to notarize:
#   NOTARY_PROFILE                         a keychain profile made once with `xcrun notarytool store-credentials`
#   or APPLE_ID + APPLE_TEAM_ID + APPLE_APP_PASSWORD   an app-specific password
# Optional: VERSION, BUILD, SPARKLE_FEED_URL + SPARKLE_PUBLIC_KEY (turn on in-app updates), SPARKLE_PRIVATE_KEY_FILE (sign the update),
#           SKIP_NOTARIZE=1 (sign and package only, to test the steps before an Apple account is ready).
set -euo pipefail
cd "$(dirname "$0")/.."

: "${DEVELOPER_ID_IDENTITY:?set DEVELOPER_ID_IDENTITY to your \"Developer ID Application: ...\" identity}"
VERSION="${VERSION:-0.1.0}"
BUILD="${BUILD:-1}"
export VERSION BUILD DEVELOPER_ID_IDENTITY

notarize() { # notarize <file>: submit, wait, fail loudly with Apple's log if it is rejected
  [ "${SKIP_NOTARIZE:-0}" = 1 ] && { echo "SKIP_NOTARIZE: not notarizing $1"; return; }
  local out
  if [ -n "${NOTARY_PROFILE:-}" ]; then
    out=$(xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)
  else
    : "${APPLE_ID:?set NOTARY_PROFILE, or APPLE_ID, APPLE_TEAM_ID and APPLE_APP_PASSWORD}" "${APPLE_TEAM_ID:?}" "${APPLE_APP_PASSWORD:?}"
    out=$(xcrun notarytool submit "$1" --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD" --wait --output-format json)
  fi
  echo "$out"
  if ! echo "$out" | grep -q '"status" *: *"Accepted"'; then
    id=$(echo "$out" | sed -n 's/.*"id" *: *"\([^"]*\)".*/\1/p' | head -1)
    echo "Notarization was not accepted. Apple's log:" >&2
    if [ -n "${NOTARY_PROFILE:-}" ]; then xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" >&2
    else xcrun notarytool log "$id" --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD" >&2; fi
    exit 1
  fi
}
staple() { [ "${SKIP_NOTARIZE:-0}" = 1 ] || xcrun stapler staple "$1"; }

scripts/bundle.sh
APP="dist/forkhand.app"
ZIP="dist/forkhand-${VERSION}.zip"
DMG="dist/forkhand-${VERSION}.dmg"
rm -f "$ZIP" "$DMG"

# 1. The app: zip it the way Apple wants (ditto, not Finder), notarize, staple the ticket into the app.
ditto -c -k --keepParent "$APP" "dist/notarize.zip"
notarize "dist/notarize.zip"
rm -f "dist/notarize.zip"
staple "$APP"

# 2. The update archive, made from the stapled app so an update installs without a network check.
ditto -c -k --keepParent "$APP" "$ZIP"

# 3. The disk image people download: the app next to an Applications shortcut.
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/forkhand.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "forkhand" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
codesign --force --timestamp --sign "$DEVELOPER_ID_IDENTITY" "$DMG"
notarize "$DMG"
staple "$DMG"

# 4. Check what a person's Mac will check.
codesign --verify --deep --strict --verbose=2 "$APP"
if [ "${SKIP_NOTARIZE:-0}" != 1 ]; then
  spctl --assess --type execute --verbose "$APP"
  xcrun stapler validate "$APP"
  xcrun stapler validate "$DMG"
fi

# 5. Sparkle: sign the zip with the EdDSA key and write the appcast entry.
if [ -n "${SPARKLE_PRIVATE_KEY_FILE:-}" ]; then
  SIGN="$(find .build/artifacts -type f -name sign_update | head -1)"
  [ -x "$SIGN" ] || { echo "Sparkle's sign_update not found; run swift build first" >&2; exit 1; }
  SIG="$("$SIGN" --ed-key-file "$SPARKLE_PRIVATE_KEY_FILE" "$ZIP")"   # prints: sparkle:edSignature="..." length="..."
  URL_BASE="${DOWNLOAD_URL_BASE:-https://example.invalid/download}"
  cat > dist/appcast-item.xml <<XML
    <item>
      <title>${VERSION}</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>${BUILD}</sparkle:version>
      <sparkle:shortVersionString>${VERSION}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <enclosure url="${URL_BASE}/forkhand-${VERSION}.zip" type="application/octet-stream" ${SIG}/>
    </item>
XML
  echo "Wrote dist/appcast-item.xml"
fi

echo "Done: $DMG and $ZIP"
