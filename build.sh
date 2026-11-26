#!/bin/zsh
# ./build.sh        local build: installs ~/Applications/$NAME.app, borrows Adobe's file icons from this Mac.
# ./build.sh dist   shareable build: no Adobe artwork, Developer ID signed, notarized, zipped into build/.
# Version comes from ./VERSION; build number is the commit count.
# Each run builds into its own build/<timestamp> folder; nothing is deleted.
set -euo pipefail
cd "${0:a:h}"
MODE="${1:-local}"
NAME='Open The Right Damn Version!'
EXE=OpenTheRightDamnVersion
VERSION=$(cat VERSION)
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1)
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
OUT="build/$(date +%Y%m%d-%H%M%S)"
C="$OUT/$NAME.app/Contents"

mkdir -p "$C/MacOS" "$C/Resources"
for arch in arm64 x86_64; do
  swiftc -O -target $arch-apple-macos12.0 -o "$OUT/trv-$arch" main.swift
done
lipo -create "$OUT/trv-arm64" "$OUT/trv-x86_64" -output "$C/MacOS/$EXE"
cp icon/AppIcon.icns "$C/Resources/"

icon() { [[ "$MODE" == local ]] && echo "<key>CFBundleTypeIconFile</key><string>$1</string>" || true; }
if [[ "$MODE" == local ]]; then
  AE=$(ls -d "/Applications/Adobe After Effects 20"??/"Adobe After Effects 20"??.app | tail -1)
  PR=$(ls -d "/Applications/Adobe Premiere Pro 20"??/"Adobe Premiere Pro 20"??.app | tail -1)
  cp "$AE/Contents/Resources/ae_aep_stable.icns" "$AE/Contents/Resources/ae_aet_stable.icns" "$C/Resources/"
  cp "$PR/Contents/Resources/pr_proj_primary.icns" "$C/Resources/"
fi
cat > "$C/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>studio.marton.otrdv</string>
  <key>CFBundleName</key><string>${NAME}</string>
  <key>CFBundleDisplayName</key><string>${NAME}</string>
  <key>CFBundleExecutable</key><string>${EXE}</string>
  <key>NSHumanReadableCopyright</key><string>Copyright The UTRDVS Corporation.</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD}</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleDocumentTypes</key><array>
    <dict><key>CFBundleTypeName</key><string>After Effects Project</string>
      <key>CFBundleTypeExtensions</key><array><string>aep</string></array>
      $(icon ae_aep_stable.icns)
      <key>CFBundleTypeRole</key><string>Editor</string><key>LSHandlerRank</key><string>Alternate</string></dict>
    <dict><key>CFBundleTypeName</key><string>After Effects Project Template</string>
      <key>CFBundleTypeExtensions</key><array><string>aet</string></array>
      $(icon ae_aet_stable.icns)
      <key>CFBundleTypeRole</key><string>Editor</string><key>LSHandlerRank</key><string>Alternate</string></dict>
    <dict><key>CFBundleTypeName</key><string>Premiere Pro Project</string>
      <key>CFBundleTypeExtensions</key><array><string>prproj</string><string>PRPROJ</string></array>
      $(icon pr_proj_primary.icns)
      <key>CFBundleTypeRole</key><string>Editor</string><key>LSHandlerRank</key><string>Alternate</string></dict>
    <dict><key>CFBundleTypeName</key><string>InDesign Document</string>
      <key>CFBundleTypeExtensions</key><array><string>indd</string></array>
      <key>CFBundleTypeRole</key><string>Editor</string><key>LSHandlerRank</key><string>Alternate</string></dict>
  </array>
</dict></plist>
PLIST

if [[ "$MODE" == local ]]; then
  codesign --force -s - "$OUT/$NAME.app"
  APP="$HOME/Applications/$NAME.app"
  if [ -e "$APP" ]; then mv "$APP" "$OUT/previous-$NAME.app"; "$LSREG" -u "$OUT/previous-$NAME.app" || true; fi
  mv "$OUT/$NAME.app" "$APP"
  "$LSREG" -f "$APP"
  echo "installed $APP — $("$APP/Contents/MacOS/$EXE" --version)"
else
  ID=$(security find-identity -v -p codesigning | grep -o '"Developer ID Application: [^"]*"' | head -1 | tr -d '"')
  [ -n "$ID" ] || { echo "No 'Developer ID Application' certificate in the keychain. Create one in Xcode > Settings > Accounts > Manage Certificates."; exit 1; }
  codesign --force --options runtime --timestamp -s "$ID" "$OUT/$NAME.app"
  ditto -c -k --keepParent "$OUT/$NAME.app" "$OUT/upload.zip"
  # One-time setup: xcrun notarytool store-credentials OTRDV
  xcrun notarytool submit "$OUT/upload.zip" --keychain-profile OTRDV --wait
  xcrun stapler staple "$OUT/$NAME.app"
  ditto -c -k --keepParent "$OUT/$NAME.app" "$OUT/OTRDV-$VERSION.zip"
  echo "shareable: $OUT/OTRDV-$VERSION.zip"
fi
