#!/bin/bash
set -eu
cd "$(dirname "$0")"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" Sources/{Localization,Queue,Server,Scheduler}.swift Tests/Tests.swift -o "$dir/tests"
"$dir/tests" -AppleLanguages '(en)'
"$dir/tests" -AppleLanguages '(zh-Hans)'
