# Releasing forkhand

A release is a signed, notarized disk image plus an update feed. Tag a commit and CI does the rest; the same steps run locally with
`scripts/release.sh`.

## One-time setup

1. **Apple Developer ID.** In the Apple Developer account, create a *Developer ID Application* certificate. Export it from Keychain Access as a
   `.p12` with a password.
2. **Notarization password.** At appleid.apple.com create an app-specific password for notarization.
3. **Update signing key.** Sparkle signs each update with an EdDSA key, separate from the Apple certificate:
   ```bash
   swift build   # fetches Sparkle
   .build/artifacts/sparkle/Sparkle/bin/generate_keys            # stores the private key in your Keychain, prints the public key
   .build/artifacts/sparkle/Sparkle/bin/generate_keys -x sparkle.key   # exports the private key to a file; keep it out of git
   ```
4. **GitHub repository settings.**

   | Kind | Name | Value |
   |---|---|---|
   | Secret | `MACOS_CERT_P12` | `base64 -i cert.p12` |
   | Secret | `MACOS_CERT_PASSWORD` | the `.p12` password |
   | Secret | `APPLE_ID` | the Apple ID email |
   | Secret | `APPLE_TEAM_ID` | the 10-character team id |
   | Secret | `APPLE_APP_PASSWORD` | the app-specific password |
   | Secret | `SPARKLE_PRIVATE_KEY` | the contents of `sparkle.key` |
   | Variable | `SPARKLE_PUBLIC_KEY` | the public key `generate_keys` printed |

   The public key is not secret; it is baked into every build so the app can check that an update came from you.

## Cutting a release

```bash
git tag v0.2.0 && git push origin v0.2.0
```

CI builds, signs with the hardened runtime, notarizes the app and the disk image, staples both, signs the update archive, adds an entry to
`appcast.xml` (keeping the older ones) and publishes `forkhand-0.2.0.dmg`, `forkhand-0.2.0.zip` and `appcast.xml` on the GitHub release.
Installed copies find it at `releases/latest/download/appcast.xml`.

The build number is the workflow run number, so it only goes up, which is what Sparkle compares. The version is the tag.

## Trying it locally

```bash
# Sign and package without an Apple account (skips notarization; Gatekeeper will still warn on another Mac):
DEVELOPER_ID_IDENTITY="Developer ID Application: Name (TEAMID)" SKIP_NOTARIZE=1 scripts/release.sh

# The full path, with a notary profile saved once by `xcrun notarytool store-credentials forkhand-notary`:
DEVELOPER_ID_IDENTITY="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=forkhand-notary VERSION=0.2.0 BUILD=2 scripts/release.sh
```

A plain `scripts/bundle.sh` makes a local, ad-hoc signed app and leaves "Check for Updates" off.

## If notarization is rejected

The script prints Apple's log. The usual causes: a nested binary that was not signed with the hardened runtime and a timestamp, a
`get-task-allow` entitlement left in a debug build, or an archive made with Finder instead of `ditto`.

## The old signing identity

`scripts/bundle.sh` still accepts a local identity named "Better Git Local Signing" as well as "forkhand Local Signing". It only keeps
Keychain "Always Allow" stable across local rebuilds; it plays no part in releases.
