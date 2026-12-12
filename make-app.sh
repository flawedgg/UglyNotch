#!/bin/bash
# Builds UglyNotch.app you can double-click or drag into Applications.
set -e
cd "$(dirname "$0")"
swift build -c release
APP=UglyNotch.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
cp .build/release/UglyNotch "$APP/Contents/MacOS/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>UglyNotch</string>
  <key>CFBundleIdentifier</key><string>com.uglynotch.app</string>
  <key>CFBundleExecutable</key><string>UglyNotch</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>10</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSCalendarsFullAccessUsageDescription</key><string>UglyNotch shows your next events in the Calendar widget.</string>
  <key>NSBluetoothAlwaysUsageDescription</key><string>UglyNotch shows when AirPods and other Bluetooth devices connect, with their battery.</string>
  <key>NSContactsUsageDescription</key><string>UglyNotch lets you message and call your contacts from the island.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>UglyNotch shows where you are on the map and gives directions from there.</string>
  <key>NSLocationUsageDescription</key><string>UglyNotch shows where you are on the map and gives directions from there.</string>
  <key>NSAppleEventsUsageDescription</key><string>UglyNotch reads and controls what's playing in Spotify and Music.</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
# Each build has a new signature, so macOS's old Accessibility approval no longer matches.
# Clear it so the new build asks again instead of silently not working.
tccutil reset Accessibility com.uglynotch.app >/dev/null 2>&1 || true
echo "Built $APP. Drag it into Applications, open it, and allow Accessibility when asked."
