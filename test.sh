#!/bin/sh
set -eu
cd "$(dirname "$0")"
folder=$(mktemp -d "${TMPDIR:-/private/tmp}/wxlive-test.XXXXXXXX")
trap 'rm -f "$folder/checks" "$folder/logincheck"; rmdir "$folder"' EXIT
compile() {
  xcrun swiftc -parse-as-library -module-cache-path "${SWIFT_MODULE_CACHE_PATH:-${TMPDIR:-/private/tmp}/wxwindowkit-live-modules}" mac/Stream.swift "$@"
}
case "${1:-unit}" in
  unit)
    compile mac/Surface.swift tests/Markers.swift tests/Checks.swift -o "$folder/checks"
    "$folder/checks" ;;
  login)
    [ "$(./wxlive status)" = running ]
    /usr/local/bin/docker --context desktop-linux exec wxwindowkit-live-4 sh -ec '
      id=$(xprop -root _NET_ACTIVE_WINDOW | awk "{print \$NF}")
      xprop -id "$id" WM_CLASS | grep -qi wechat
      xwininfo -id "$id" | awk "/Width:/{w=\$2} /Height:/{h=\$2} END{exit !(w==280 && h==380)}"'
    compile tests/Markers.swift tests/LoginCheck.swift -o "$folder/logincheck"
    "$folder/logincheck" ;;
  bench)
    python3 tests/bench.py ;;
  offline)
    docker=/usr/local/bin/docker
    [ "$("$docker" context inspect desktop-linux --format '{{(index .Endpoints "docker").Host}}')" = "unix://$HOME/.docker/run/docker.sock" ]
    "$docker" --context desktop-linux build --target compile -t wxwindowkit/offline:4.0 linux
    "$docker" --context desktop-linux run --rm --init -i --network none --cap-drop ALL --security-opt no-new-privileges \
      --user 1101:1101 --workdir /tmp --env DISPLAY=:78 wxwindowkit/offline:4.0 sh -ec '
        gcc -Wall -Wextra -Werror -x c - -o /tmp/check -lX11
        Xvfb :78 -nolisten tcp -screen 0 1120x736x24 -noreset &
        i=0; until xdpyinfo >/dev/null 2>&1; do i=$((i+1)); [ "$i" -lt 30 ]; sleep 0.1; done
        /tmp/check
        dbus-run-session -- openbox --sm-disable --startup "touch /tmp/wm-ready" >/dev/null 2>&1 &
        i=0
        until [ -e /tmp/wm-ready ]; do
          i=$((i+1)); [ "$i" -lt 50 ]; sleep 0.1
        done
        TEST_OPENBOX=1 /tmp/check
      ' <tests/offline.c ;;
  *) exit 2 ;;
esac
