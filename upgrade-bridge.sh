#!/bin/sh
# Side-by-side upgrade for an existing desktop. Do not retag the
# client's image, replace its original executable or stop the container.
set -eu
cd "$(dirname "$0")"
docker=/usr/local/bin/docker
if [ ! -x "$docker" ]; then
    for candidate in /opt/homebrew/bin/docker /Applications/Docker.app/Contents/Resources/bin/docker; do
        if [ -x "$candidate" ]; then docker=$candidate; break; fi
    done
fi
engine() { "$docker" --context desktop-linux "$@"; }
fail() { echo "$1" >&2; exit 1; }
name=wxwindowkit-live-4
dest=/usr/local/bin/wxpipe-5.0
[ "$("$docker" context inspect desktop-linux --format '{{(index .Endpoints "docker").Host}}' 2>/dev/null)" = "unix://$HOME/.docker/run/docker.sock" ] || fail '仅支持本机 Docker Desktop'
server=$(engine version --format '{{.Server.Version}}' 2>/dev/null) || fail '请先启动 Docker Desktop'
[ -n "${server#"${server%%[![:space:]]*}"}" ] && [ "$server" != '<no value>' ] || fail '请先启动 Docker Desktop'
status=$(./wxlive status) || exit 1
[ "$status" = running ] || fail "请先确认现有微信桌面正在运行。"
id=$(engine inspect --type container -f '{{.Id}}' "$name")
dir=$(mktemp -d "${TMPDIR:-/private/tmp}/wx-bridge.XXXXXXXX")
trap 'rm -f "$dir/wxpipe"; rmdir "$dir"' EXIT
engine build --platform linux/amd64 --target bridge --output "type=local,dest=$dir" linux
test -s "$dir/wxpipe"
chmod 755 "$dir/wxpipe"
digest=$(shasum -a 256 "$dir/wxpipe" | awk '{print $1}')
matches() {
    engine exec "$id" test -x "$1" &&
    [ "$(engine exec "$id" sha256sum "$1" | awk '{print $1}')" = "$digest" ]
}
[ "$(./wxlive status)" = running ] &&
[ "$(engine inspect --type container -f '{{.Id}}' "$name")" = "$id" ] || fail "微信桌面已变化，停止更新。"
if engine exec "$id" test -e "$dest"; then
    matches "$dest" || fail "发现不同版本的同名程序，已保留原文件。"
else
    engine exec "$id" test ! -L "$dest" || fail "目标路径异常。"
    engine cp "$dir/wxpipe" "$id:$dest"
    matches "$dest" || fail "程序校验失败。请保留原视窗和容器。"
fi
echo "视窗连接程序已校验。请使用新版 Mac 视窗重新连接。"
