#!/bin/zsh
# Builds Prompt Cam and installs it to ~/Applications/Prompt Cam.app
set -e
cd "$(dirname "$0")"
swift build -c release
APP="$HOME/Applications/Prompt Cam.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp .build/release/PromptCam "$APP/Contents/MacOS/PromptCam"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Installed: $APP"
