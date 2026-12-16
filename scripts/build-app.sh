#!/usr/bin/env bash
# Builds build/LocalhostControlCenter.app from the SwiftPM release build and
# signs it: with the local development identity when scripts/dev-signing.sh has
# created one (macOS then keeps the app's permissions across rebuilds), ad hoc otherwise.
#
#   ./scripts/build-app.sh              build the bundle for this Mac's architecture
#   ./scripts/build-app.sh --install    also copy it to ~/Applications and launch it
#   ./scripts/build-app.sh --universal  build one binary for Apple silicon and Intel
#   ./scripts/build-app.sh --adhoc      sign ad hoc even if the development identity exists
#
# Releases are built with --universal --adhoc by scripts/package-release.sh.
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="LocalhostControlCenter"
BUILD_DIR="build"
APP_DIR="$BUILD_DIR/$APP_NAME.app"
INSTALL_DIR="$HOME/Applications"

install=0
universal=0
adhoc=0
for arg in "$@"; do
  case "$arg" in
    --install) install=1 ;;
    --universal) universal=1 ;;
    --adhoc) adhoc=1 ;;
    -h|--help)
      awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg (use --install, --universal, --adhoc or --help)" >&2
      exit 2
      ;;
  esac
done

# --disable-sandbox lets SwiftPM run inside environments that already sandbox the shell.
build_args=(-c release --disable-sandbox)
if [[ $universal -eq 1 ]]; then
  build_args+=(--arch arm64 --arch x86_64)
fi

echo "==> swift build ${build_args[*]}"
swift build "${build_args[@]}"
BIN_DIR="$(swift build "${build_args[@]}" --show-bin-path)"

echo "==> Assembling $APP_DIR"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP_DIR/Contents/MacOS/$APP_NAME"
cp Resources/Info.plist "$APP_DIR/Contents/Info.plist"
cp shell/lcc.zsh "$APP_DIR/Contents/Resources/lcc.zsh"
cp shell/lcc-agent.zsh "$APP_DIR/Contents/Resources/lcc-agent.zsh"
cp shell/lcc-guard.zsh "$APP_DIR/Contents/Resources/lcc-guard.zsh"
if [[ -f Resources/AppIcon.icns ]]; then
  cp Resources/AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"
fi
printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"

if [[ $universal -eq 1 ]]; then
  archs="$(lipo -archs "$APP_DIR/Contents/MacOS/$APP_NAME")"
  for arch in arm64 x86_64; do
    if [[ " $archs " != *" $arch "* ]]; then
      echo "error: the universal binary has no $arch slice (it has: $archs)" >&2
      exit 1
    fi
  done
  echo "==> Architectures: $archs"
fi

DEV_KEYCHAIN="$HOME/Library/Developer/LocalhostControlCenter/dev-signing.keychain-db"
DEV_IDENTITY="Localhost Control Center Development"
if [[ $adhoc -eq 0 && -f "$DEV_KEYCHAIN" ]]; then
  echo "==> Signing ($DEV_IDENTITY)"
  security unlock-keychain -p "" "$DEV_KEYCHAIN"
  codesign --force --deep --keychain "$DEV_KEYCHAIN" --sign "$DEV_IDENTITY" "$APP_DIR"
elif [[ $adhoc -eq 1 ]]; then
  echo "==> Signing (ad hoc)"
  codesign --force --deep --sign - "$APP_DIR"
else
  echo "==> Signing (ad hoc; run scripts/dev-signing.sh to keep permissions across rebuilds)"
  codesign --force --deep --sign - "$APP_DIR"
fi
codesign --verify --strict "$APP_DIR"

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
