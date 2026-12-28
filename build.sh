#!/bin/sh
# Builds "Script Status.app" into ./build. "./build.sh install" also copies it to /Applications.
set -eu
cd "$(dirname "$0")"
app="build/Script Status.app"
version="${VERSION:-1.0.0}"
# Build for the Mac doing the building.
arch="$(uname -m)"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
swiftc -parse-as-library -O -target "$arch-apple-macosx14.0" Sources/*.swift -o "$app/Contents/MacOS/ScriptStatus"
cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.mpbunce.scriptalerts</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleName</key><string>Script Status</string>
  <key>CFBundleExecutable</key><string>ScriptStatus</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
EOF
codesign --force --sign - "$app"
echo "Built $PWD/$app"
if [ "${1:-}" = "install" ]; then
  rm -rf "/Applications/Script Status.app"
  cp -R "$app" /Applications/
  rm -rf "$app"
  echo "Installed /Applications/Script Status.app"
fi
