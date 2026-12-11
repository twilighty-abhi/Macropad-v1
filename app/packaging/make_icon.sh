#!/bin/zsh
# Regenerates app/Resources/AppIcon.icns from make_icon.swift (no external assets).
#   ./packaging/make_icon.sh
set -euo pipefail
HERE="${0:A:h}"
OUT="$HERE/../Resources/AppIcon.icns"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
SET="$TMP/AppIcon.iconset"; mkdir -p "$SET"
swift "$HERE/make_icon.swift" "$TMP/icon-1024.png"
for s in 16 32 128 256 512; do
  sips -z $s $s "$TMP/icon-1024.png" --out "$SET/icon_${s}x${s}.png" >/dev/null
  d=$(( s * 2 ))
  sips -z $d $d "$TMP/icon-1024.png" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
mkdir -p "${OUT:h}"
iconutil -c icns "$SET" -o "$OUT"
echo "Wrote $OUT"
