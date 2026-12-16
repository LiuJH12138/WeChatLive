#!/bin/sh
set -eu
umask 077
mkdir -p "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
# Only the entrypoint of this single-display container runs this branch.
# docker start reuses PIDs, so Xvfb can interpret a previous lock as live.
if [ "$#" = 0 ]; then
  rm -f /tmp/.X78-lock /tmp/.X11-unix/X78
  exec dbus-run-session -- "$0" runtime
fi
export XAUTHORITY="$HOME/.Xauthority"
touch "$XAUTHORITY"
xauth add "$DISPLAY" . "$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
Xvfb "$DISPLAY" -auth "$XAUTHORITY" -nolisten tcp -screen 0 "${WXLIVE_GEOMETRY:-1280x840}x24" -dpi 96 -noreset >/dev/null 2>&1 &
xvfb=$!
n=0
until xdpyinfo >/dev/null 2>&1; do
  n=$((n+1)); if [ "$n" -ge 100 ]; then echo display-not-ready >&2; exit 1; fi
  sleep 0.1
done
xset s off
openbox >/dev/null 2>&1 &
wm=$!
sleep 0.4
xsetroot -solid '#1d2825'
# Do not forward application output, credentials, images or account data to Docker logs.
echo display-ready
/opt/wechat/wechat >/dev/null 2>&1 &
client=$!
finish() {
  kill -TERM "$client" 2>/dev/null || :
  wait "$client" || :
  kill -TERM "$wm" "$xvfb" 2>/dev/null || :
}
trap 'finish; exit 0' TERM INT
wait "$client" || { status=$?; echo "client-closed-$status" >&2; exit "$status"; }
