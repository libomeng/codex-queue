#!/bin/bash
set -eu
cd "$(dirname "$0")"
app="${1:-./Codex Queue.app}"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
mkdir -p "$dir/Queue.iconset" "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -O Sources/*.swift -o "$dir/CodexQueue"
swift Icon.swift "$dir/Queue.iconset"
iconutil -c icns "$dir/Queue.iconset" -o "$app/Contents/Resources/Queue.icns"
cp Info.plist "$app/Contents/"
mv "$dir/CodexQueue" "$app/Contents/MacOS/"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "Built $app"
