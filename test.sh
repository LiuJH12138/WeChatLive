#!/bin/sh
set -eu
cd "$(dirname "$0")"
folder=$(mktemp -d "${TMPDIR:-/private/tmp}/wxlive-test.XXXXXXXX")
trap 'rm -f "$folder/checks" "$folder/logincheck"; rmdir "$folder"' EXIT
compile() {
  xcrun swiftc -parse-as-library -module-cache-path "${SWIFT_MODULE_CACHE_PATH:-${TMPDIR:-/private/tmp}/wxwindowkit-live-modules}" mac/Stream.swift "$@"
}
case "${1:-unit}" in
  transfer) sh tests/transfer.sh ;;
  files) /usr/bin/python3 -I -B tests/files.py ;;
  unit)
    compile mac/Surface.swift mac/Native.swift mac/Files.swift tests/Markers.swift tests/Checks.swift -o "$folder/checks"
    "$folder/checks"
    /usr/bin/python3 -I -B tests/build.py
    /usr/bin/python3 -I -B tests/contracts.py
    /usr/bin/python3 -I -B tests/stage.py ;;
  login)
    [ "$(./wxlive status)" = running ]
    /usr/local/bin/docker --context desktop-linux exec wxwindowkit-live-4 sh -ec '
      id=$(xprop -root _NET_ACTIVE_WINDOW | awk "{print \$NF}")
      xprop -id "$id" WM_CLASS | grep -qi wechat
      xwininfo -id "$id" | awk "/Width:/{w=\$2} /Height:/{h=\$2} END{exit !(w==280 && h==380)}"'
    compile tests/Markers.swift tests/LoginCheck.swift -o "$folder/logincheck"
    "$folder/logincheck" ;;
  bench)
    /usr/bin/python3 -I -B tests/bench.py ;;
  offline)
    docker=/usr/local/bin/docker
    [ "$("$docker" context inspect desktop-linux --format '{{(index .Endpoints "docker").Host}}')" = "unix://$HOME/.docker/run/docker.sock" ]
    "$docker" --context desktop-linux build --target compile -t wxwindowkit/offline:4.0 linux
    COPYFILE_DISABLE=1 tar --format ustar -cf - tests/offline.c tests/guards.c | "$docker" --context desktop-linux run --rm --init -i --network none --cap-drop ALL --security-opt no-new-privileges \
      --user 1101:1101 --workdir /tmp --env DISPLAY=:78 wxwindowkit/offline:4.0 sh -ec '
        tar -xf - tests/offline.c tests/guards.c
        gcc -Wall -Wextra -Werror tests/offline.c -o /tmp/check -lX11
        gcc -Wall -Wextra -Werror tests/guards.c -o /tmp/guards -lX11
        Xvfb :78 -nolisten tcp -screen 0 1120x736x24 -noreset >/tmp/test-xvfb.log 2>&1 &
        i=0; until xdpyinfo >/dev/null 2>&1; do i=$((i+1)); [ "$i" -lt 30 ]; sleep 0.1; done
        /tmp/guards
        /tmp/check
        dbus-run-session -- openbox --sm-disable --startup "touch /tmp/wm-ready" >/dev/null 2>&1 &
        i=0
        until [ -e /tmp/wm-ready ]; do
          i=$((i+1)); [ "$i" -lt 50 ]; sleep 0.1
        done
        TEST_OPENBOX=1 /tmp/check
      ' ;;
  *) exit 2 ;;
esac
