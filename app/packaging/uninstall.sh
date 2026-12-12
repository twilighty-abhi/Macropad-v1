#!/bin/zsh
# Removes CutPad: quits it, unregisters the login item, deletes the app (both
# /Applications and ~/Applications), its settings and profiles, its TCC permissions, and the
# old companion LaunchAgent (com.cutpad.companion) if present.
#   ./packaging/uninstall.sh [--yes]
set -uo pipefail
BUNDLE_ID="com.cutpad.app"
YES=0
for a in "$@"; do
  case "$a" in
    -y|--yes) YES=1 ;;
    *) echo "usage: $0 [--yes]" >&2; exit 2 ;;
  esac
done

APPS=()
for p in /Applications/CutPad.app "$HOME/Applications/CutPad.app"; do [[ -d "$p" ]] && APPS+=("$p"); done
SUPPORT="$HOME/Library/Application Support/CutPad"
AGENT="$HOME/Library/LaunchAgents/com.cutpad.companion.plist"

echo "This will remove:"
for p in "${APPS[@]}"; do echo "  $p"; done
[[ -d "$SUPPORT" ]] && echo "  $SUPPORT (your profiles)"
echo "  CutPad preferences ($BUNDLE_ID), login item and privacy permissions"
[[ -f "$AGENT" ]] && echo "  $AGENT (old companion agent)"
if (( ! YES )); then
  read -r "reply?Continue? [y/N] "
  [[ "$reply" == [yY]* ]] || { echo "Cancelled."; exit 1; }
fi

# Quit first (it holds the pad's serial port).
if pgrep -xq CutPad; then
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 &
  QPID=$!
  for _ in {1..50}; do pgrep -xq CutPad || break; sleep 0.1; done
  kill $QPID 2>/dev/null
  pgrep -xq CutPad && { pkill -TERM -x CutPad; sleep 1; }
  pgrep -xq CutPad && pkill -KILL -x CutPad
fi

# Login item (SMAppService.mainApp): only the app itself can unregister it, so run it once
# in that mode (it exits right away without touching the pad). Removing the bundle also makes
# Background Task Management drop the entry eventually.
for p in "${APPS[@]}"; do
  "$p/Contents/MacOS/CutPad" --unregister-login-item >/dev/null 2>&1 &
  UPID=$!
  for _ in {1..50}; do kill -0 $UPID 2>/dev/null || break; sleep 0.1; done
  kill $UPID 2>/dev/null
done

# Old companion LaunchAgent.
if [[ -f "$AGENT" ]] || launchctl print "gui/$(id -u)/com.cutpad.companion" >/dev/null 2>&1; then
  launchctl bootout "gui/$(id -u)/com.cutpad.companion" 2>/dev/null
  rm -f "$AGENT"
  echo "Removed companion LaunchAgent"
fi

# cutpad CLI links that build_app.sh made (only links into a CutPad.app; never a real file).
for l in /usr/local/bin/cutpad "$HOME/.local/bin/cutpad"; do
  if [[ -L "$l" && "$(readlink "$l")" == */CutPad.app/Contents/Helpers/cutpad ]]; then
    rm -f "$l" && echo "Removed $l"
  fi
done

for p in "${APPS[@]}"; do
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$p" >/dev/null 2>&1
  rm -rf "$p" && echo "Removed $p"
done
rm -rf "$SUPPORT" && echo "Removed $SUPPORT"
defaults delete "$BUNDLE_ID" >/dev/null 2>&1
rm -f "$HOME/Library/Preferences/$BUNDLE_ID.plist"
rm -rf "$HOME/Library/Caches/$BUNDLE_ID" "$HOME/Library/HTTPStorages/$BUNDLE_ID" "$HOME/Library/Saved Application State/$BUNDLE_ID.savedState"
tccutil reset All "$BUNDLE_ID" >/dev/null 2>&1 && echo "Reset privacy permissions for $BUNDLE_ID"
echo "CutPad uninstalled."
