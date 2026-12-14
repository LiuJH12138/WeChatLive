#!/bin/sh
set -eu
cd "$(dirname "$0")"
app=WeChatLive.app
mkdir -p "$app/Contents/MacOS"
cp mac/Info.plist "$app/Contents/"
xcrun swiftc -O -whole-module-optimization -parse-as-library -module-cache-path "${SWIFT_MODULE_CACHE_PATH:-${TMPDIR:-/private/tmp}/wxwindowkit-live-modules}" mac/*.swift -o "$app/Contents/MacOS/WeChatLive"
/usr/bin/codesign -s - --force --identifier local.wxwindowkit.live "$app"
/usr/bin/codesign --verify --strict "$app"
