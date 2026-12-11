#!/bin/zsh
# Packages app/build/CutPad.app into app/build/CutPad-<version>.dmg: a compressed (HFS+ ULFO,
# LZFSE) read-only image with CutPad.app next to an /Applications symlink for drag-install.
# Builds the app first if it's missing.
#   ./packaging/make_dmg.sh
set -euo pipefail
HERE="${0:A:h}"
ROOT="${HERE:h}"
APP="$ROOT/build/CutPad.app"
[[ -d "$APP" ]] || "$ROOT/build_app.sh"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="$ROOT/build/CutPad-$VERSION.dmg"

codesign --verify --deep --strict "$APP"
STAGE="$(mktemp -d)"; trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/CutPad.app"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG"
# HFS+ compresses to about half the size of APFS for a payload this small (1.3 vs 2.6 MB).
hdiutil create -quiet -volname "CutPad $VERSION" -srcfolder "$STAGE" -fs HFS+ \
  -format ULFO -ov "$DMG"
# Sign the image too when the app has a real identity (helps Gatekeeper; ad-hoc can't).
ID="$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
if [[ -n "$ID" ]]; then codesign --force -s "$ID" --identifier com.cutpad.app.dmg --timestamp=none "$DMG"; fi
hdiutil verify -quiet "$DMG"
echo "Built $DMG ($(( $(stat -f%z "$DMG") / 1024 )) KB)"
