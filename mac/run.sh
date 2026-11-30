#!/bin/sh
# Builds ResourcePill.app and opens it. It has to be a real .app: macOS only lets an app with these
# usage texts ask for the microphone and the Mac's own sound.
set -e
cd "$(dirname "$0")"
cargo build --release
app=target/ResourcePill.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp target/release/ResourcePill "$app/Contents/MacOS/"
cat > "$app/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>ResourcePill</string>
<key>CFBundleIdentifier</key><string>com.resourcepill.mac</string>
<key>CFBundleExecutable</key><string>ResourcePill</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.2.0</string>
<key>LSMinimumSystemVersion</key><string>14.6</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSMicrophoneUsageDescription</key><string>To transcribe what you say. It stays on this Mac.</string>
<key>NSAudioCaptureUsageDescription</key><string>To transcribe the other people in a call. It stays on this Mac.</string>
<key>NSDocumentsFolderUsageDescription</key><string>To save your transcripts.</string>
</dict></plist>
EOF
codesign --force --sign - "$app"
pkill -x ResourcePill && sleep 2 || true
open "$app"
