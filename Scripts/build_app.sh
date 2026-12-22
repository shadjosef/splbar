#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="SPLBar"
BUILD_DIR="$ROOT/dist"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
INSTALL_TO_APPS=true
UNIVERSAL=false

for arg in "$@"; do
  case "$arg" in
    --no-install) INSTALL_TO_APPS=false ;;
    --universal) UNIVERSAL=true ;;
  esac
done

cd "$ROOT"
if [[ "$UNIVERSAL" == "true" ]]; then
  echo "==> Building $APP_NAME (release universal arm64 + x86_64)..."
  swift build -c release --arch arm64 --arch x86_64
  BIN_PATH="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/$APP_NAME"
else
  echo "==> Building $APP_NAME (release native)..."
  swift build -c release
  BIN_PATH="$(swift build -c release --show-bin-path)/$APP_NAME"
fi

if [[ ! -x "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> Packaging $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
strip -x "$APP_BUNDLE/Contents/MacOS/$APP_NAME" 2>/dev/null || true
cp "$ROOT/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
if [[ -f "$ROOT/Resources/AppIcon.icns" ]]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

# Sign with optional Developer ID (SIGN_IDENTITY) or stable ad-hoc bundle identifier
SIGN_ID="${SIGN_IDENTITY:--}"
codesign --force --sign "$SIGN_ID" --identifier "com.shadjosef.splbar" "$APP_BUNDLE"

echo "==> Built: $APP_BUNDLE ($(du -sh "$APP_BUNDLE" | awk '{print $1}'))"
lipo -info "$APP_BUNDLE/Contents/MacOS/$APP_NAME" || true

if [[ "$INSTALL_TO_APPS" == "true" ]]; then
  echo "==> Installing to /Applications/$APP_NAME.app..."
  osascript -e 'tell application "SPLBar" to quit' 2>/dev/null || true
  for _ in 1 2 3 4 5; do
    pgrep -x "$APP_NAME" >/dev/null || break
    sleep 0.25
  done
  if pgrep -x "$APP_NAME" >/dev/null; then
    pkill -x "$APP_NAME" 2>/dev/null || true
    sleep 0.3
  fi
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP_BUNDLE" "/Applications/$APP_NAME.app"
  echo "==> Installed: /Applications/$APP_NAME.app"
fi
