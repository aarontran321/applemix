#!/bin/zsh
# Builds OrchardMixer.app into ./build. Usage: scripts/build-app.sh [--install]
set -euo pipefail
cd "${0:A:h}/.."
# Universal (Apple silicon + Intel) build; products land in .build/apple/Products/Release.
swift build -c release --arch arm64 --arch x86_64
BIN=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/OrchardMixer
APP=build/OrchardMixer.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/OrchardMixer"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/Assets.car "$APP/Contents/Resources/"  # from scripts/make-icon.swift
strip -x "$APP/Contents/MacOS/OrchardMixer" 2>/dev/null || true
# Sign with a stable identity when available: macOS ties the System Audio Recording permission to the
# signature, and an ad-hoc signature changes every build (re-prompting each time). Override with SIGN_ID.
# SIGN_ID=- forces an ad-hoc signature (CI has no certificate).
SIGN_ID=${SIGN_ID:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/{print $2; exit}')}
SIGN_ID=${SIGN_ID:--}
# Notarization needs a secure timestamp, which only a Developer ID signature can carry.
TIMESTAMP=--timestamp=none; [[ "$SIGN_ID" == *"Developer ID"* ]] && TIMESTAMP=--timestamp
codesign --force --sign "$SIGN_ID" --options runtime "$TIMESTAMP" --entitlements Resources/OrchardMixer.entitlements "$APP"
[[ "$SIGN_ID" == "-" ]] && echo "Signed with: ad-hoc" || echo "Signed with: $SIGN_ID"
echo "Built $APP ($(du -sh "$APP" | cut -f1))"
if [[ "${1:-}" == "--install" ]]; then
  pkill -x 'OrchardMixer|AppleMix' 2>/dev/null || true
  # AppleMix.app is this app under its old name.
  rm -rf /Applications/OrchardMixer.app /Applications/AppleMix.app && cp -R "$APP" /Applications/
  open /Applications/OrchardMixer.app
  echo "Installed to /Applications"
fi
