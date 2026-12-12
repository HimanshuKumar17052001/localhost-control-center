#!/usr/bin/env bash
# Packages a release into build/release/: builds the app for Apple silicon and Intel,
# signs it ad hoc and writes
#
#   LocalhostControlCenter-<version>.dmg   the app and a link to /Applications
#   LocalhostControlCenter-<version>.zip   the app alone
#   SHA256SUMS                             checksums of both
#
# The version comes from Resources/Info.plist. Nothing is uploaded: on a v* tag,
# .github/workflows/release.yml runs this script and attaches the files to the release.
#
#   ./scripts/package-release.sh
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="LocalhostControlCenter"
VOLUME_NAME="Localhost Control Center"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
APP="build/$APP_NAME.app"
OUT_DIR="build/release"
DMG="$APP_NAME-$VERSION.dmg"
ZIP="$APP_NAME-$VERSION.zip"

./scripts/build-app.sh --universal --adhoc

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
chmod 755 "$STAGE"   # mktemp makes it 700, which would become the volume's own mode
ditto "$APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"

echo "==> $OUT_DIR/$DMG"
# hdiutil sometimes fails with "Resource busy" on CI runners; a retry is enough.
for attempt in 1 2 3; do
  if hdiutil create -volname "$VOLUME_NAME" -srcfolder "$STAGE" -format UDZO -ov "$OUT_DIR/$DMG"; then
    break
  fi
  if [[ $attempt -eq 3 ]]; then
    echo "error: hdiutil create failed 3 times" >&2
    exit 1
  fi
  sleep 5
done
hdiutil verify "$OUT_DIR/$DMG"

echo "==> $OUT_DIR/$ZIP"
ditto -c -k --keepParent "$APP" "$OUT_DIR/$ZIP"

(cd "$OUT_DIR" && shasum -a 256 "$DMG" "$ZIP" > SHA256SUMS)
echo "==> $OUT_DIR/SHA256SUMS"
cat "$OUT_DIR/SHA256SUMS"
