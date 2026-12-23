#!/bin/bash
# Membuat installer .dmg (seret ke Applications). Jalankan setelah build-app.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
VER="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)"
APP="build/Ganti Vokal.app"
STAGE="build/dmg"
DMG="build/GantiVokal-v${VER}.dmg"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cp "docs/Cara pasang.txt" "$STAGE/Cara pasang.txt"
hdiutil create -volname "Ganti Vokal" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
hdiutil verify "$DMG"
echo "Selesai: $(pwd)/$DMG"
