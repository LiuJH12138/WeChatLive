#!/bin/sh
set -eu
cd "$(dirname "$0")"
. ../scripts/bundle.sh
prepare_bundle WXTransfer.app local.wxwindowkit.transfer
cp Info.plist "$bundle/Contents/"
xcrun swiftc -O -parse-as-library -module-cache-path "${SWIFT_MODULE_CACHE_PATH:-${TMPDIR:-/private/tmp}/wx-pair-modules}" Pair.swift -o "$bundle/Contents/MacOS/WXTransfer"
"$bundle/Contents/MacOS/WXTransfer" --check
install_bundle
