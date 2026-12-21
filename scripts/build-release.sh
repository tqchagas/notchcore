#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

VERSION="${VERSION:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' App/Info.plist)}"
ARCH_MODE="${ARCH_MODE:-arm64}" # arm64 or universal
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
DERIVED_DATA="${DERIVED_DATA:-$ROOT_DIR/.build-xcode}"
DIST_DIR="$ROOT_DIR/dist"

echo "==> Building NotchCore v${VERSION} (${ARCH_MODE}, Release)"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "error: xcodegen is required (brew install xcodegen)" >&2
  exit 1
fi

xcodegen generate

XCODE_ARCH_ARGS=()
if [[ "$ARCH_MODE" == "universal" ]]; then
  XCODE_ARCH_ARGS+=(ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO)
else
  XCODE_ARCH_ARGS+=(ARCHS="arm64" ONLY_ACTIVE_ARCH=NO)
fi

xcodebuild \
  -project NotchCore.xcodeproj \
  -scheme NotchCore \
  -configuration Release \
  -derivedDataPath "$DERIVED_DATA" \
  -skipPackagePluginValidation \
  CODE_SIGN_IDENTITY="$SIGN_IDENTITY" \
  "${XCODE_ARCH_ARGS[@]}" \
  build

BUILT_APP="$DERIVED_DATA/Build/Products/Release/NotchCore.app"
if [[ ! -d "$BUILT_APP" ]]; then
  echo "error: Built app not found at $BUILT_APP" >&2
  exit 1
fi

rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR"

APP_OUT="$DIST_DIR/NotchCore.app"
ditto "$BUILT_APP" "$APP_OUT"

HELPER_BIN="$APP_OUT/Contents/Helpers/notchcore-hook"
if [[ ! -f "$HELPER_BIN" ]]; then
  echo "error: Embedded helper missing at $HELPER_BIN" >&2
  exit 1
fi
chmod +x "$HELPER_BIN"

echo "==> Signing nested helper and app bundle (identity: $SIGN_IDENTITY)"
codesign --force --options runtime --sign "$SIGN_IDENTITY" "$HELPER_BIN"
codesign --force --options runtime --entitlements "$ROOT_DIR/App/NotchCore.entitlements" --sign "$SIGN_IDENTITY" "$APP_OUT"

echo "==> Verifying bundle signature & contents"
codesign --verify --deep --strict --verbose=2 "$APP_OUT"

if [[ ! -f "$APP_OUT/Contents/Resources/AppIcon.icns" ]]; then
  echo "warning: AppIcon.icns not found in Resources" >&2
fi

ZIP_NAME="NotchCore-${VERSION}-${ARCH_MODE}.zip"
DMG_NAME="NotchCore-${VERSION}-${ARCH_MODE}.dmg"

echo "==> Creating ZIP archive: dist/$ZIP_NAME"
ditto -c -k --sequesterRsrc --keepParent "$APP_OUT" "$DIST_DIR/$ZIP_NAME"

echo "==> Creating DMG installer: dist/$DMG_NAME"
STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/notchcore-dmg.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT

ditto "$APP_OUT" "$STAGE_DIR/NotchCore.app"
ln -s /Applications "$STAGE_DIR/Applications"

cat << EOF > "$STAGE_DIR/First Launch Guide.txt"
NotchCore v${VERSION}
====================

1. Drag NotchCore.app into the Applications folder.
2. Open NotchCore from Applications (or Spotlight).

Note on macOS Gatekeeper (unsigned / ad-hoc direct release):
If macOS says Apple could not verify NotchCore or reports it is damaged,
run this once in Terminal after copying NotchCore.app to /Applications:

    xattr -cr /Applications/NotchCore.app
    open /Applications/NotchCore.app

Launch at Login:
Open the NotchCore Settings tab (or click the NotchCore menu bar icon)
and toggle "Launch NotchCore at Login".
EOF

hdiutil create \
  -volname "NotchCore ${VERSION}" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$DIST_DIR/$DMG_NAME"

echo "==> Computing SHA-256 checksums"
(
  cd "$DIST_DIR"
  shasum -a 256 "$DMG_NAME" "$ZIP_NAME" > SHA256SUMS.txt
)

echo ""
echo "Release artifacts ready in $DIST_DIR:"
ls -lh "$DIST_DIR/$DMG_NAME" "$DIST_DIR/$ZIP_NAME" "$DIST_DIR/SHA256SUMS.txt"
cat "$DIST_DIR/SHA256SUMS.txt"
