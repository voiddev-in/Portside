#!/bin/sh
set -eu
cd "$(dirname "$0")"
app=".build/Portside.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" .build/cache
swiftc -O -whole-module-optimization -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path .build/cache Sources/*.swift -o .build/Portside
cp .build/Portside "$app/Contents/MacOS/Portside"
cp Info.plist "$app/Contents/Info.plist"
cp Artwork/Portside.icns "$app/Contents/Resources/"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
printf 'Built %s\n' "$app"
