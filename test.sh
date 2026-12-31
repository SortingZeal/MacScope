#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
sdk="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
swiftc="$(/usr/bin/xcrun --find swiftc)"
mkdir -p bin cache
"$swiftc" -swift-version 5 -target arm64-apple-macos13.0 -module-cache-path "$PWD/cache" -sdk "$sdk" src/{Collector,HTML,Network,Session,Model}.swift tests/main.swift -o bin/check
bin/check
