#!/bin/sh
set -eu
cd "$(dirname "$0")"

work=$(mktemp -d "${TMPDIR:-/tmp}/portside-checks.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
  -module-cache-path "$work/modules" \
  Sources/Launcher.swift Sources/Telemetry.swift Sources/Services.swift Tests/Checks.swift \
  -o "$work/checks"

# Include shell metacharacters to check the directory is passed as a path.
folder="$work/a service's \$folder"
mkdir "$folder"
"$work/checks" "$folder"
