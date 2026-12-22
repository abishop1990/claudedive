#!/bin/bash
# Builds build/Claudedive.app.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product Claudedive

app=build/Claudedive.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/Claudedive "$app/Contents/MacOS/"
swift scripts/make-icon.swift "$app/Contents/Resources/AppIcon.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.claudedive.app</string>
  <key>CFBundleName</key><string>Claudedive</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleExecutable</key><string>Claudedive</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Claudedive listens while voice is turned on.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Claudedive turns what you say into a task.</string>
</dict></plist>
PLIST
# macOS ties permission grants to the signature. An ad-hoc one changes on every build, so prefer
# a certificate named "Claudedive Local" when the keychain has one.
if [[ -z "${SIGN_IDENTITY:-}" ]] && security find-identity -p codesigning | grep -q '"Claudedive Local"'; then
  SIGN_IDENTITY="Claudedive Local"
fi
codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
echo "Built $app"
