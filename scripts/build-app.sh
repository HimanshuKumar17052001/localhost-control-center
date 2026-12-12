#!/usr/bin/env bash
# Builds build/LocalhostControlCenter.app from the SwiftPM release build and
# signs it: with the local development identity when scripts/dev-signing.sh has
# created one (macOS then keeps the app's permissions across rebuilds), ad hoc otherwise.
#
#   ./scripts/build-app.sh            build the bundle
#   ./scripts/build-app.sh --install  also copy it to ~/Applications and launch it
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="LocalhostControlCenter"
BUILD_DIR="build"
APP_DIR="$BUILD_DIR/$APP_NAME.app"
INSTALL_DIR="$HOME/Applications"

install=0
for arg in "$@"; do
  case "$arg" in
    --install) install=1 ;;
    -h|--help)
      sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Unknown option: $arg (use --install or --help)" >&2
      exit 2
      ;;
  esac
done

# --disable-sandbox lets SwiftPM run inside environments that already sandbox the shell.
echo "==> swift build -c release"
swift build -c release --disable-sandbox
BIN_DIR="$(swift build -c release --disable-sandbox --show-bin-path)"

echo "==> Assembling $APP_DIR"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP_DIR/Contents/MacOS/$APP_NAME"
cp Resources/Info.plist "$APP_DIR/Contents/Info.plist"
cp shell/lcc.zsh "$APP_DIR/Contents/Resources/lcc.zsh"
if [[ -f Resources/AppIcon.icns ]]; then
  cp Resources/AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"
fi
printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"

DEV_KEYCHAIN="$HOME/Library/Developer/LocalhostControlCenter/dev-signing.keychain-db"
DEV_IDENTITY="Localhost Control Center Development"
if [[ -f "$DEV_KEYCHAIN" ]]; then
  echo "==> Signing ($DEV_IDENTITY)"
  security unlock-keychain -p "" "$DEV_KEYCHAIN"
  codesign --force --deep --keychain "$DEV_KEYCHAIN" --sign "$DEV_IDENTITY" "$APP_DIR"
else
  echo "==> Signing (ad hoc; run scripts/dev-signing.sh to keep permissions across rebuilds)"
  codesign --force --deep --sign - "$APP_DIR"
fi

echo "Built $(pwd)/$APP_DIR"

if [[ $install -eq 1 ]]; then
  echo "==> Installing to $INSTALL_DIR"
  pkill -x "$APP_NAME" 2>/dev/null || true
  mkdir -p "$INSTALL_DIR"
  rm -rf "$INSTALL_DIR/$APP_NAME.app"
  ditto "$APP_DIR" "$INSTALL_DIR/$APP_NAME.app"
  open "$INSTALL_DIR/$APP_NAME.app"
  echo "Installed $INSTALL_DIR/$APP_NAME.app"
fi
