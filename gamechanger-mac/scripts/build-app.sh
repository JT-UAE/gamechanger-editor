#!/bin/bash
# Builds "Game Changer Editor.app" in ./dist. Usage: scripts/build-app.sh
set -euo pipefail
cd "$(dirname "$0")/.."
APP="dist/Game Changer Editor.app"
VERSION="1.0"

swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/GameChanger"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/GameChanger"

# The preset library isn't in the repository (see README); bundle it if it's here.
if [ -f library/library.json ]; then
  cp library/library.json "$APP/Contents/Resources/library.json"
else
  echo "Note: library/library.json not found, so the app's preset library will be empty (see README)."
fi

ICONSET="$(mktemp -d)/AppIcon.iconset"
swift scripts/make-icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Game Changer Editor</string>
  <key>CFBundleDisplayName</key><string>Game Changer Editor</string>
  <key>CFBundleIdentifier</key><string>local.gamechanger-editor</string>
  <key>CFBundleExecutable</key><string>GameChanger</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>UTExportedTypeDeclarations</key>
  <array>
    <dict>
      <key>UTTypeIdentifier</key><string>local.gamechanger-editor.cue-row</string>
      <key>UTTypeDescription</key><string>Game Changer cue list row</string>
      <key>UTTypeConformsTo</key><array><string>public.data</string></array>
    </dict>
  </array>
  <key>NSHumanReadableCopyright</key><string>Unofficial editor. Not affiliated with Ernie Ball Music Man.</string>
</dict>
</plist>
PLIST

# Ad-hoc signature so macOS will run it on this Mac.
codesign --force --sign - "$APP"
echo "Built $APP"
