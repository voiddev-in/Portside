#!/bin/bash
set -eu
cd "$(dirname "$0")"

work=$(mktemp -d "${TMPDIR:-/tmp}/portside-checks.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
sources=()
for f in Sources/*.swift; do
    [[ "$f" == Sources/Portside.swift ]] || sources+=("$f")
done
swiftc -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
  -module-cache-path .build/cache \
  "${sources[@]}" Tests/*.swift \
  -o "$work/checks"

# Include shell metacharacters to check the directory is passed as a path.
folder="$work/a service's \$folder"
mkdir "$folder"
"$work/checks" "$folder"
