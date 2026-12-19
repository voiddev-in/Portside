#!/bin/bash
# Build a universal drag-and-drop disk image from tracked application sources.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid version" >&2; exit 1; }
mkdir -p .build/cache .build/release
work=$(mktemp -d "$PWD/.build/dmg.XXXXXXXX")
mount="$work/mounted"
cleanup() {
    if [[ -d "$mount/Portside.app" ]]; then
        hdiutil detach "$mount" -quiet || return 1
    fi
    rm -rf "$work"
}
trap cleanup EXIT

root="$work/volume"
bundle="$root/Portside.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources" "$mount"
for arch in arm64 x86_64; do
    swiftc -O -whole-module-optimization -swift-version 5 -target "$arch-apple-macosx14.0" \
        -module-cache-path .build/cache Sources/*.swift -o "$work/$arch"
done
lipo -create "$work/arm64" "$work/x86_64" -output "$bundle/MacOS/Portside"
cp -X Info.plist "$bundle/"
cp -X Artwork/Portside.icns "$bundle/Resources/"
codesign --force --sign - "$root/Portside.app"
codesign --verify --strict --all-architectures "$root/Portside.app"
ln -s /Applications "$root/Applications"

name="Portside-$version-universal.dmg"
hdiutil create -quiet -volname "Portside" -srcfolder "$root" -fs HFS+ -format UDZO "$work/$name"
hdiutil verify -quiet "$work/$name"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount" "$work/$name"
installed="$mount/Portside.app"
codesign --verify --strict --all-architectures "$installed"
archs=$(lipo -archs "$installed/Contents/MacOS/Portside")
[[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]]
test "$(readlink "$mount/Applications")" = /Applications
test "$(plutil -extract CFBundleShortVersionString raw "$installed/Contents/Info.plist")" = "$version"
diff -r "$root/Portside.app" "$installed"
hdiutil detach -quiet "$mount"
mv "$work/$name" ".build/release/$name"
(cd .build/release && shasum -a 256 "$name" > "$name.sha256" && shasum -a 256 -c "$name.sha256")
echo "Verified .build/release/$name"
