#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/cache Docs
sources=()
for f in Sources/*.swift; do
    [[ "$f" == Sources/Portside.swift ]] || sources+=("$f")
done
swiftc -D SCREENSHOTS -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path .build/cache "${sources[@]}" Tools/Screenshots.swift -o .build/screenshots
TZ=UTC .build/screenshots -AppleLocale en_US -AppleLanguages '(en)'
