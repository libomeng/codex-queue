#!/bin/bash
set -eu
cd "$(dirname "$0")"
app="Codex Queue.app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
if [[ ${GITHUB_REF_TYPE:-} == tag && "$GITHUB_REF_NAME" != "v$version" ]]; then
    echo "Tag must match v$version" >&2
    exit 1
fi
test "$(lipo -archs "$app/Contents/MacOS/CodexQueue")" = arm64
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bundle" dist
ditto "$app" "$work/bundle/$app"
cp LICENSE "$work/bundle/"
zip="Codex-Queue-$version-arm64.zip"
ditto -c -k --norsrc "$work/bundle" "dist/$zip"
ditto -x -k "dist/$zip" "$work/check"
codesign --verify --strict "$work/check/$app"
cd dist
shasum -a 256 "$zip" > SHA256SUMS.txt
