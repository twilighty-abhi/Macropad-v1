#!/bin/zsh
# Builds app/build/CutPad.app (release, stripped, signed with hardened runtime).
#   ./build_app.sh            build only
#   ./build_app.sh --test     run the headless self-test first (`CutPad --selftest`)
#   ./build_app.sh --dmg      also make build/CutPad-<version>.dmg (packaging/make_dmg.sh)
#   ./build_app.sh --install  also install to /Applications/CutPad.app (or ~/Applications if
#                             /Applications isn't writable), quitting and relaunching CutPad
#                             and link the bundled `cutpad` CLI onto PATH
#
# Environment:
#   CUTPAD_SIGN_IDENTITY  codesign identity; "-" forces ad-hoc. Default: the first
#                         "Developer ID Application" or "Apple Development" identity in the
#                         keychain, else ad-hoc. A real identity keeps the code identity stable
#                         across rebuilds, so macOS keeps CutPad's Screen Recording and
#                         Automation permissions.
#   CUTPAD_SWIFT_OPT      O (default) or Osize.
#   CUTPAD_SCRATCH        SwiftPM scratch path (default .build-app).
set -euo pipefail
# Resolve before cd: $0 may be relative (e.g. ./app/build_app.sh from the repo root).
ROOT="${0:A:h}"
cd "$ROOT"

PKG="$ROOT/packaging"
SPEC="$ROOT/../spec/profiles.default.json"
OUT="$ROOT/build"
APP="$OUT/CutPad.app"
BUNDLE_ID="com.cutpad.app"
SCRATCH="${CUTPAD_SCRATCH:-.build-app}"
VERSION="$(tr -d ' \n' < "$PKG/VERSION")"
BUILD="$(date +%Y%m%d%H%M)"
INSTALL=0; TEST=0; DMG=0
for a in "$@"; do
  case "$a" in
    --install) INSTALL=1 ;;
    --test) TEST=1 ;;
    --dmg) DMG=1 ;;
    *) echo "unknown option: $a" >&2; exit 2 ;;
  esac
done
[[ "$VERSION" =~ '^[0-9]+(\.[0-9]+){1,2}$' ]] || { echo "bad version in $PKG/VERSION: '$VERSION'" >&2; exit 1; }

# Bundled defaults always come from the spec (never a stale copy).
[[ -f "$SPEC" ]] || { echo "missing $SPEC" >&2; exit 1; }
python3 -c "import json,sys; json.load(open(sys.argv[1]))" "$SPEC"
cp "$SPEC" "$ROOT/Sources/CutPad/Resources/profiles.default.json"

if (( TEST )); then
  swift build --scratch-path "$SCRATCH"
  CUTPAD_SPEC_DEFAULT="$SPEC" "$SCRATCH/debug/CutPad" --selftest
fi

# Release build. dead_strip is SwiftPM's release default; passed explicitly so it's not lost.
SWIFT_FLAGS=(-c release --scratch-path "$SCRATCH" -Xlinker -dead_strip)
case "${CUTPAD_SWIFT_OPT:-O}" in
  O) ;;
  Osize) SWIFT_FLAGS+=(-Xswiftc -Osize) ;;
  *) echo "CUTPAD_SWIFT_OPT must be O or Osize" >&2; exit 2 ;;
esac
swift build "${SWIFT_FLAGS[@]}"
BIN_DIR="$(swift build "${SWIFT_FLAGS[@]}" --show-bin-path)"

rm -rf "$APP" "$OUT/CutPad.dSYM"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"

# Debug symbols go to build/CutPad.dSYM; the shipped binary is stripped.
if [[ -d "$BIN_DIR/CutPad.dSYM" ]]; then
  cp -R "$BIN_DIR/CutPad.dSYM" "$OUT/CutPad.dSYM"
else
  dsymutil "$BIN_DIR/CutPad" -o "$OUT/CutPad.dSYM" 2>/dev/null || echo "note: no dSYM" >&2
fi
strip -o "$APP/Contents/MacOS/CutPad" "$BIN_DIR/CutPad"

# --- cutpad CLI (cli/, spec §9): release build, bundled as Contents/Helpers/cutpad -----------
CLI_PKG="$ROOT/../cli"
CLI_SCRATCH="$CLI_PKG/.build-app"
swift build -c release --package-path "$CLI_PKG" --scratch-path "$CLI_SCRATCH" -Xlinker -dead_strip
CLI_BIN_DIR="$(swift build -c release --package-path "$CLI_PKG" --scratch-path "$CLI_SCRATCH" --show-bin-path)"
strip -o "$APP/Contents/Helpers/cutpad" "$CLI_BIN_DIR/cutpad"
# --- end cutpad CLI ------------------------------------------------------------------------

# The app reads profiles.default.json from Contents/Resources. The SwiftPM resource bundle
# (CutPad_CutPad.bundle) is only for `swift run` and would duplicate it, so it isn't shipped.
cp "$SPEC" "$APP/Contents/Resources/profiles.default.json"
# Browser extension for the meeting bridge (spec §6), revealed from Settings so the user
# can "Load unpacked" it. Optional: skipped if the folder doesn't exist yet.
EXT="$ROOT/../extension"
if [[ -d "$EXT" ]]; then
  # Dev-only files (unit tests, npm manifest) stay out of the shipped extension.
  rsync -a --exclude '.*' --exclude node_modules --exclude tests --exclude package.json \
    --exclude package-lock.json "$EXT/" "$APP/Contents/Resources/extension/"
else
  echo "note: $EXT not found; app bundle ships without the browser extension" >&2
fi
[[ -f "$ROOT/Resources/AppIcon.icns" ]] || "$PKG/make_icon.sh"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>CutPad</string>
  <key>CFBundleDisplayName</key><string>CutPad</string>
  <key>CFBundleExecutable</key><string>CutPad</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>LSUIElement</key><true/>
  <key>LSEnvironment</key><dict><key>MallocSpaceEfficient</key><string>1</string></dict>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSSupportsSuddenTermination</key><false/>
  <key>NSHumanReadableCopyright</key><string>Copyright © $(date +%Y) CutPad contributors. Licensed under the GNU GPL v3.</string>
  <key>NSAppleEventsUsageDescription</key><string>CutPad reads the URLs of open browser tabs to tell which meeting (Google Meet, Zoom) is running, so it can switch the pad to the right profile.</string>
</dict>
</plist>
EOF
plutil -lint -s "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Signing. Hardened runtime + entitlements; stable identifier so TCC grants survive rebuilds.
if [[ -n "${CUTPAD_SIGN_IDENTITY:-}" ]]; then
  IDENTITY="$CUTPAD_SIGN_IDENTITY"
else
  IDS="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  IDENTITY="$(print -r -- "$IDS" | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)"
  [[ -n "$IDENTITY" ]] || IDENTITY="$(print -r -- "$IDS" | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -1)"
  [[ -n "$IDENTITY" ]] || { IDENTITY="-"; echo "note: no signing identity found; signing ad-hoc (permissions reset on every rebuild)" >&2; }
fi
TS=(--timestamp=none)
[[ "$IDENTITY" == "Developer ID Application:"* ]] && TS=(--timestamp)
xattr -cr "$APP"
# --- cutpad CLI: nested code is signed before the bundle, with the same identity ----------
codesign --force --options runtime --identifier com.cutpad.cli "${TS[@]}" -s "$IDENTITY" "$APP/Contents/Helpers/cutpad"
# --- end cutpad CLI ------------------------------------------------------------------------
codesign --force --options runtime --entitlements "$PKG/CutPad.entitlements" \
  --identifier "$BUNDLE_ID" "${TS[@]}" -s "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP ($VERSION build $BUILD, signed: $([[ $IDENTITY == - ]] && echo ad-hoc || echo "$IDENTITY"))"
echo "  binary $(stat -f%z "$APP/Contents/MacOS/CutPad") bytes, bundle $(du -sk "$APP" | cut -f1) KB"

if (( DMG )); then
  "$PKG/make_dmg.sh"
fi

if (( INSTALL )); then
  if [[ -w /Applications ]]; then DEST_DIR=/Applications; else DEST_DIR="$HOME/Applications"; fi
  DEST="$DEST_DIR/CutPad.app"
  mkdir -p "$DEST_DIR"

  # Quit a running copy first (it holds the pad's serial port), then make sure it's gone.
  if pgrep -xq CutPad; then
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 &
    QPID=$!
    for _ in {1..50}; do pgrep -xq CutPad || break; sleep 0.1; done
    kill $QPID 2>/dev/null || true
    if pgrep -xq CutPad; then pkill -TERM -x CutPad || true; sleep 1; fi
    pgrep -xq CutPad && pkill -KILL -x CutPad || true
  fi

  # Switching from an ad-hoc build to a real identity: the old TCC grants are pinned to the
  # ad-hoc code hash and would show as "on" but not work, so clear them once (re-asked on use).
  if [[ "$IDENTITY" != "-" ]]; then
    for old in /Applications/CutPad.app "$HOME/Applications/CutPad.app"; do
      if [[ -d "$old" ]] && codesign -dv "$old" 2>&1 | grep -q '^Signature=adhoc'; then
        tccutil reset ScreenCapture "$BUNDLE_ID" >/dev/null 2>&1 || true
        tccutil reset AppleEvents "$BUNDLE_ID" >/dev/null 2>&1 || true
        echo "Previous install was ad-hoc signed; reset its Screen Recording and Automation grants"
        break
      fi
    done
  fi

  # Copy beside the destination, then swap, so a failed copy never leaves a broken app.
  TMP="$DEST_DIR/.CutPad.app.installing"
  rm -rf "$TMP"
  ditto "$APP" "$TMP"
  rm -rf "$DEST"
  mv "$TMP" "$DEST"
  # An older per-user copy would shadow or duplicate the installed one.
  if [[ "$DEST_DIR" == /Applications && -d "$HOME/Applications/CutPad.app" ]]; then
    rm -rf "$HOME/Applications/CutPad.app"
    echo "Removed old $HOME/Applications/CutPad.app"
  fi
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" >/dev/null 2>&1 || true
  echo "Installed $DEST"

  # --- cutpad CLI: symlink onto PATH (/usr/local/bin if writable, else ~/.local/bin) -------
  if [[ -d /usr/local/bin && -w /usr/local/bin ]]; then LINK_DIR=/usr/local/bin; else LINK_DIR="$HOME/.local/bin"; fi
  mkdir -p "$LINK_DIR"
  ln -sfn "$DEST/Contents/Helpers/cutpad" "$LINK_DIR/cutpad"
  echo "Linked $LINK_DIR/cutpad -> $DEST/Contents/Helpers/cutpad"
  if [[ ":$PATH:" != *":$LINK_DIR:"* ]]; then
    echo "note: $LINK_DIR is not on your PATH; add it, e.g. echo 'export PATH=\"$LINK_DIR:\$PATH\"' >> ~/.zshrc"
  fi
  # --- end cutpad CLI ----------------------------------------------------------------------
  open "$DEST"
fi
