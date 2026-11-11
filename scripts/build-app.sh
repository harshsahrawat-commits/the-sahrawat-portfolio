#!/bin/zsh
# Builds "The Sahrawat Portfolio.app" and copies it into ~/Applications.
# Usage: scripts/build-app.sh [--no-install]
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="The Sahrawat Portfolio"
BUNDLE_ID="com.sahrawat.tsp"
VERSION="0.1.0"
OUT="build/$APP_NAME.app"

echo "Building (release)…"
swift build -c release --product TSPApp
BIN_DIR="$(swift build -c release --show-bin-path)"

rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$BIN_DIR/TSPApp" "$OUT/Contents/MacOS/TSP"
for b in "$BIN_DIR"/*.bundle; do cp -R "$b" "$OUT/Contents/Resources/"; done

echo "Drawing the icon…"
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET"
swift scripts/make-icon.swift Sources/TSPApp/Resources/Fonts/BricolageGrotesque.ttf "$ICONSET" >/dev/null
iconutil -c icns "$ICONSET" -o "$OUT/Contents/Resources/AppIcon.icns"

cat > "$OUT/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>TSP</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.finance</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Private. For the Sahrawat family only.</string>
</dict>
</plist>
PLIST

# Sign every build with Harsh's own "TSP Signing" certificate when it is on this Mac (made once in Keychain Access →
# Certificate Assistant → Create a Certificate, type Code Signing). macOS then sees each build as the same app, so
# "Always Allow" for the keychain survives rebuilds. Only names and fingerprints are looked up; no key is read or exported.
# A self-made certificate is listed as "not trusted", which is fine for signing on this Mac, so `-v` (which hides it) is
# not used. An expired or revoked one is skipped. Signing by fingerprint means two certificates with the same name can't
# make codesign stop as "ambiguous". If signing with it fails (keychain locked, access denied), or there is no
# certificate, the app is signed for this Mac only, as before (a new signature each build).
IDENTITY="TSP Signing"
FINGERPRINT="$(security find-identity -p codesigning 2>/dev/null \
  | awk -v name="\"$IDENTITY\"" 'index($0, name) && $0 !~ /EXPIRED|REVOKED/ { print $2; exit }' || true)"
SIGN_WITH="-"
if [[ -n "$FINGERPRINT" ]]; then
  if codesign --force --deep --sign "$FINGERPRINT" "$OUT" >/dev/null 2>&1; then
    SIGN_WITH="$FINGERPRINT"
    echo "Signed with \"$IDENTITY\"."
  else
    echo "Couldn't sign with \"$IDENTITY\" (the keychain may be locked, or access was denied)."
    echo "Signing for this Mac only instead: macOS will ask for keychain access again after this update."
  fi
fi
if [[ "$SIGN_WITH" == "-" ]]; then
  codesign --force --deep --sign - "$OUT" >/dev/null
  [[ -z "$FINGERPRINT" ]] && echo "Signed for this Mac only (no \"$IDENTITY\" certificate found)."
fi

if [[ "${1:-}" != "--no-install" ]]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/$APP_NAME.app"
  cp -R "$OUT" "$HOME/Applications/"
  echo "Installed to ~/Applications/$APP_NAME.app"
else
  echo "Built $OUT"
fi
