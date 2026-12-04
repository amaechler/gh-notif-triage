#!/bin/bash
# Builds the menu bar app, installs it to ~/Applications and restarts it.
set -euo pipefail
cd "$(dirname "$0")"

NAME="GH Notif Triage"
APP=".build/$NAME.app"
DEST="$HOME/Applications/$NAME.app"

# config.json5 is personal and not tracked; start it from the template.
[ -f config.json5 ] || cp config.example.json5 config.json5

swift build -c release
.build/release/GHNotifTriage --self-test

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/GHNotifTriage "$APP/Contents/MacOS/"
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>GHNotifTriage</string>
  <key>CFBundleIdentifier</key><string>com.amaechler.gh-notif-triage</string>
  <key>CFBundleName</key><string>GH Notif Triage</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
EOF
codesign --sign - --force "$APP"

# The app reads its rules from ~/.config; point that at the config in this folder.
mkdir -p "$HOME/.config/gh-notif-triage"
ln -sf "$PWD/config.json5" "$HOME/.config/gh-notif-triage/config.json5"

pkill -x GHNotifTriage || true
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R "$APP" "$DEST"
open "$DEST"
echo "installed $DEST"
