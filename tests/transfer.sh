#!/bin/sh
# Exercise both sides of the relay on an offline Docker network. No live
# container, phone, pairing profile on disk or published port is required.
set -eu
cd "$(dirname "$0")/.."
engine() { /usr/local/bin/docker --context desktop-linux "$@"; }
[ "$(/usr/local/bin/docker context inspect desktop-linux --format '{{(index .Endpoints "docker").Host}}')" = "unix://$HOME/.docker/run/docker.sock" ]
test -x /usr/local/bin/qrencode
dir=$(mktemp -d "${TMPDIR:-/private/tmp}/wx-tunnel-test.XXXXXXXX")
trap 'rm -f "$dir/image" "$dir/check"; rmdir "$dir"' EXIT
engine build --no-cache-filter build --progress=plain --iidfile "$dir/image" transfer
xcrun swiftc -parse-as-library -module-cache-path "${SWIFT_MODULE_CACHE_PATH:-${TMPDIR:-/private/tmp}/wx-pair-modules}" transfer/Pair.swift -o "$dir/check"
"$dir/check" --check
if "$dir/check" --offline 192.168.99.8 172.17.123.45 "sha256:$(printf '%064d' 0)"; then
    echo "Missing image was accepted" >&2; exit 1
fi
"$dir/check" --offline 192.168.99.8 172.17.123.45 "$(cat "$dir/image")"
test -z "$(engine ps -aq --filter 'name=^/wxwindowkit-transfer-offline-test$')"
echo "PASS  relay startup failure, QR generation, heartbeat and clean shutdown"
