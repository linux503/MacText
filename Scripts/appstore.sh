#!/usr/bin/env bash
set -euo pipefail

# Mac App Store: sandboxed universal build (no self-update) → signed .pkg → upload
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

ASC_KEY_ID="${ASC_KEY_ID:-66L3FK43K6}"
ASC_ISSUER_ID="${ASC_ISSUER_ID:-ad4883ab-8a88-41af-8c7d-706f8c66e999}"
APP_SIGN="3rd Party Mac Developer Application: Liang Qi (NFYZYS2VLL)"
PKG_SIGN="3rd Party Mac Developer Installer: Liang Qi (NFYZYS2VLL)"

OUT="$ROOT/build/AppStore"
APP="$OUT/MacText.app"
PKG="$OUT/MacText.pkg"
rm -rf "$OUT"
mkdir -p "$OUT"

for arch in arm64 x86_64; do
  echo "==> Build $arch (APPSTORE)"
  swift build -c release --arch "$arch" --build-path "$ROOT/.build/appstore-$arch" -Xswiftc -DAPPSTORE
done
lipo -create \
  "$ROOT/.build/appstore-arm64/release/MacText" \
  "$ROOT/.build/appstore-x86_64/release/MacText" \
  -output "$OUT/MacText-universal"

echo "==> Assemble bundle"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$OUT/MacText-universal" "$APP/Contents/MacOS/MacText"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$ROOT/Resources/MacTextIcon.png" "$APP/Contents/Resources/MacTextIcon.png"
cp "$ROOT/AppStore/MacText_MacAppStore.provisionprofile" "$APP/Contents/embedded.provisionprofile"
printf 'APPL????' > "$APP/Contents/PkgInfo"
PLIST="$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :LSApplicationCategoryType string public.app-category.developer-tools" "$PLIST"
/usr/libexec/PlistBuddy -c "Add :ITSAppUsesNonExemptEncryption bool false" "$PLIST"
lipo -archs "$APP/Contents/MacOS/MacText"

echo "==> Sign"
codesign --force --timestamp --options runtime \
  --entitlements "$ROOT/AppStore/MacText-AppStore.entitlements" \
  --sign "$APP_SIGN" "$APP"
codesign --verify --strict --verbose=2 "$APP"

echo "==> Package"
productbuild --component "$APP" /Applications --sign "$PKG_SIGN" "$PKG"

echo "==> Validate + upload"
xcrun altool --validate-app -f "$PKG" -t macos --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID"
xcrun altool --upload-app -f "$PKG" -t macos --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID"
echo "Uploaded $PKG"
