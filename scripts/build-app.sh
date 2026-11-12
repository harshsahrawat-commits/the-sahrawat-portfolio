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

# Signing. macOS ties "Always Allow" for a keychain item to the app that asked. For an item in the login keychain it
# also records a partition: "teamid:<team>" for an app signed by an Apple-issued certificate, but "cdhash:<this build>"
# for any other, so a self-made certificate still gets a new box for every item after each code change (tested
# 2026-11-12 with a throwaway keychain in ~/Library/Keychains). An "Apple Development" certificate carries a team, so it
# is used first when one is on this Mac; then the self-made "TSP Signing"; then this Mac only (ad hoc).
# Only certificate names, fingerprints and expiry dates are looked up; no key is read or exported.

# Prints the fingerprint of the signing identity whose listing contains $1 and whose certificate ($2, by name) expires
# last. Expired or revoked ones are skipped. With $3 = "valid", only identities macOS trusts count (an Apple certificate
# whose intermediate is missing would make codesign fail); without it, "not trusted" is allowed, as a self-made
# certificate is always listed that way and `security find-identity -v` would hide it.
pick_identity() {
  local listing="$1" name="$2" valid="${3:-}" best="" best_end=0 fp end secs
  local -a fps flags
  flags=(-p codesigning); [[ "$valid" == "valid" ]] && flags=(-v -p codesigning)
  fps=(${(f)"$(security find-identity $flags 2>/dev/null \
    | awk -v p="$listing" '$1 ~ /\)$/ && index($0, p) && $0 !~ /EXPIRED|REVOKED/ { print $2 }' | sort -u || true)"})
  for fp in $fps; do
    end="$(security find-certificate -a -Z -p -c "$name" 2>/dev/null \
      | awk -v fp="$fp" '/^SHA-1 hash:/ { on = ($3 == fp) } on' | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2 || true)"
    secs="$(LC_ALL=C date -j -f "%b %d %T %Y %Z" "$end" +%s 2>/dev/null || echo 0)"
    if [[ -z "$best" ]] || (( secs > best_end )); then best="$fp"; best_end=$secs; fi
  done
  print -r -- "$best"
}

SIGNER="Apple Development"
FINGERPRINT="$(pick_identity '"Apple Development: ' 'Apple Development' valid)"
if [[ -z "$FINGERPRINT" ]]; then
  SIGNER="TSP Signing"
  FINGERPRINT="$(pick_identity '"TSP Signing"' 'TSP Signing')"
fi
if [[ -n "$FINGERPRINT" ]]; then
  echo "Signing with \"$SIGNER\"… (if macOS asks to let codesign use it, Harsh chooses Always Allow)"
  if ! SIGN_ERROR="$(codesign --force --deep --sign "$FINGERPRINT" "$OUT" 2>&1 >/dev/null)"; then
    # Installing an ad-hoc build over the signed one would bring back a keychain box for every item, so stop instead.
    echo "Couldn't sign with \"$SIGNER\". codesign said:"
    echo "$SIGN_ERROR"
    echo "Nothing was installed; the app in ~/Applications is unchanged. Unlock the keychain or allow codesign, then run this again."
    exit 1
  fi
else
  if security find-identity -p codesigning 2>/dev/null | grep '"TSP Signing"' | grep -q EXPIRED; then
    echo "The \"TSP Signing\" certificate has expired. Make a new one (README), or use an Apple Development certificate."
  fi
  INSTALLED="$HOME/Applications/$APP_NAME.app"
  if [[ "${1:-}" != "--no-install" && -z "${TSP_SIGN_AD_HOC:-}" ]] && codesign -dv "$INSTALLED" 2>&1 | grep -q "^Authority="; then
    # The installed app is signed with a certificate; an ad-hoc build over it would bring back every keychain box.
    echo "No usable signing certificate, and the installed app is signed with one, so nothing was installed."
    echo "Fix the certificate, or run again with TSP_SIGN_AD_HOC=1 to install an app signed for this Mac only."
    exit 1
  fi
  echo "Signing for this Mac only (no signing certificate found)…"
  codesign --force --deep --sign - "$OUT" >/dev/null
fi

if [[ "${1:-}" != "--no-install" ]]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/$APP_NAME.app"
  cp -R "$OUT" "$HOME/Applications/"
  echo "Installed to ~/Applications/$APP_NAME.app"
else
  echo "Built $OUT"
fi
