#!/bin/sh
set -eu
cd "$(dirname "$0")"
. ./scripts/bundle.sh
prepare_bundle WeChatLive.app local.wxwindowkit.live
mkdir -p "$bundle/Contents/Resources/files"
cp wxlive "$bundle/Contents/Resources/"
cp files/reader.py files/export.py files/stage.py "$bundle/Contents/Resources/files/"
cp mac/Info.plist "$bundle/Contents/"
xcrun swiftc -O -whole-module-optimization -parse-as-library -module-cache-path "${SWIFT_MODULE_CACHE_PATH:-${TMPDIR:-/private/tmp}/wxwindowkit-live-modules}" mac/*.swift -o "$bundle/Contents/MacOS/WeChatLive"
install_bundle
