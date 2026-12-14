#!/bin/sh
set -eu
cd "$(dirname "$0")"
bundle=WXTransfer.app
mkdir -p "$bundle/Contents/MacOS"
cp Info.plist "$bundle/Contents/"
xcrun swiftc -O -parse-as-library -module-cache-path "${SWIFT_MODULE_CACHE_PATH:-${TMPDIR:-/private/tmp}/wx-pair-modules}" Pair.swift -o "$bundle/Contents/MacOS/WXTransfer"
codesign --force --sign - --identifier local.wxwindowkit.transfer "$bundle"
codesign --verify --strict "$bundle"
"$bundle/Contents/MacOS/WXTransfer" --check
