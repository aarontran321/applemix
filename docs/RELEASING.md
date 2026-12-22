# Releasing

1. As you go, add a line for each change under `## [Unreleased]` in [CHANGELOG.md](../CHANGELOG.md).
2. On an up-to-date, clean `main`, run `Tools/release.sh` (patch), `Tools/release.sh minor`, `major` or an explicit `X.Y.Z`. It runs the tests, sets the version in `Resources/Info.plist` and the Homebrew cask, dates the changelog, commits, tags `vX.Y.Z` and pushes.
3. The tag starts the [Release workflow](https://github.com/aarontran321/orchardmixer/actions/workflows/release.yml), which builds, signs and checks the app, then publishes `OrchardMixer-X.Y.Z.zip`, its `.sha256`, and `OrchardMixer.zip` with the changelog section as the notes.

Signing and notarization use these optional repository secrets. Without a certificate the release is signed ad hoc, and its notes warn that the permission must be allowed again after updating.

| Secret | What it is |
|---|---|
| `MACOS_CERTIFICATE_P12` | The signing certificate and its private key, exported as `.p12` and base64-encoded (`base64 -i cert.p12 \| pbcopy`) |
| `MACOS_CERTIFICATE_PASSWORD` | The password of that `.p12` |
| `MACOS_SIGN_ID` | Optional: the identity name, e.g. `Developer ID Application: Name (TEAMID)`. Detected from the certificate if unset |
| `APPLE_ID`, `APPLE_TEAM_ID`, `APPLE_APP_PASSWORD` | Optional: notarize with `notarytool`. Needs a Developer ID Application certificate; skipped otherwise |
