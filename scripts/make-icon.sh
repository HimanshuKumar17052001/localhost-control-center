#!/bin/zsh
# Draws the app icon (scripts/make-icon.swift) and packs it into Resources/AppIcon.icns,
# which build-app.sh puts in the app. Run it after changing the drawing:
#   ./scripts/make-icon.sh
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swift scripts/make-icon.swift "$work/icon-1024.png" >/dev/null
iconset="$work/AppIcon.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
  sips -z $size $size "$work/icon-1024.png" --out "$iconset/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z $double $double "$work/icon-1024.png" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o Resources/AppIcon.icns
cp "$work/icon-1024.png" docs/images/icon.png
sips -z 256 256 docs/images/icon.png >/dev/null
echo "Wrote Resources/AppIcon.icns and docs/images/icon.png"
