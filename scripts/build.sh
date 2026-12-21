#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p dist
app="$(mktemp -d)/wingames.app"
mkdir -p .build/App.iconset "$app/Contents/"{MacOS,Resources}
export MACOSX_DEPLOYMENT_TARGET=14.0
swiftc -O -module-cache-path .build/cache Sources/*.swift -o "$app/Contents/MacOS/wingames"
swift -module-cache-path .build/cache scripts/icon.swift "$app"
cp Info.plist "$app/Contents"
cp Guide.html "$app/Contents/Resources/"
cp windows/Power.ps1 "$app/Contents/Resources/"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
ditto --norsrc "$app" dist/wingames.app
ditto -c -k --norsrc --keepParent "$app" dist/wingames.zip
# Desktop file providers may attach Finder metadata to the generated bundle.
xattr -d com.apple.FinderInfo dist/wingames.app 2>/dev/null || true
codesign --verify dist/wingames.app
