#!/bin/bash
# Build Slate.app (no Xcode project) and optionally install to ~/Applications.  ./build.sh [install]
set -euo pipefail
cd "$(dirname "$0")"
APP=".build/Slate.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/Slate.icns "$APP/Contents/Resources/Slate.icns"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos14.0 \
  -o "$APP/Contents/MacOS/Slate" Sources/Core.swift Sources/Ingest.swift Sources/Safety.swift Sources/CaptureOne.swift Sources/Resolve.swift Sources/Notify.swift Sources/App.swift
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Slate</string>
<key>CFBundleDisplayName</key><string>Slate</string>
<key>CFBundleIdentifier</key><string>io.github.darrenc-e.slate</string>
<key>CFBundleExecutable</key><string>Slate</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>Slate</string>
<key>NSAppleEventsUsageDescription</key><string>Slate asks Capture One to create and open your shoot's catalog.</string>
<key>NSRemovableVolumesUsageDescription</key><string>Slate reads your camera card to copy the photos and videos into your project.</string>
<key>CFBundleShortVersionString</key><string>0.7</string>
<key>CFBundleVersion</key><string>9</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
<key>NSHumanReadableCopyright</key><string>MIT licence</string>
</dict></plist>
PL
# Optional stable signing identity (keeps macOS permission grants across rebuilds): SIGN_ID env or a .sign-id file.
SIGN_ID="${SIGN_ID:-$(cat .sign-id 2>/dev/null || echo -)}"
codesign --force --options runtime --entitlements Resources/Slate.entitlements --sign "$SIGN_ID" "$APP" 2>/dev/null || codesign --force --options runtime --entitlements Resources/Slate.entitlements --sign - "$APP"
if [ "${1:-}" = "install" ]; then
  mkdir -p ~/Applications; rm -rf ~/Applications/Slate.app; cp -R "$APP" ~/Applications/
  echo "installed → ~/Applications/Slate.app"
fi
echo "built $APP"
