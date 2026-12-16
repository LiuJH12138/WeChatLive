#!/bin/sh
set -eu
cd "$(dirname "$0")"
docker=/usr/local/bin/docker
if [ ! -x "$docker" ]; then
    for candidate in /opt/homebrew/bin/docker /Applications/Docker.app/Contents/Resources/bin/docker; do
        if [ -x "$candidate" ]; then docker=$candidate; break; fi
    done
fi
fail() { printf '%s\n' "$1" >&2; exit 1; }
[ "$("$docker" context inspect desktop-linux --format '{{(index .Endpoints "docker").Host}}' 2>/dev/null)" = "unix://$HOME/.docker/run/docker.sock" ] || fail '仅支持本机 Docker Desktop'
server=$("$docker" --context desktop-linux version --format '{{.Server.Version}}' 2>/dev/null) || fail '请先启动 Docker Desktop'
[ -n "${server#"${server%%[![:space:]]*}"}" ] && [ "$server" != '<no value>' ] || fail '请先启动 Docker Desktop'
if "$docker" --context desktop-linux container inspect wxwindowkit-live-4 >/dev/null 2>&1; then
  echo '已有独立桌面。请保留现有容器与镜像，使用新名称构建升级版。' >&2
  exit 1
fi
dir=$(mktemp -d "${TMPDIR:-/private/tmp}/wxlive-build.XXXXXXXX")
trap 'rm -f "$dir/wechat.deb" "$dir/launch.sh" "$dir/Dockerfile" "$dir/transport.c" "$dir/.dockerignore"; rmdir "$dir"' EXIT
cp linux/Dockerfile linux/launch.sh linux/transport.c linux/.dockerignore "$dir/"
curl -fL --proto '=https' --proto-redir '=https' --retry 3 -o "$dir/wechat.deb" 'https://dldir1v6.qq.com/weixin/Universal/Linux/WeChatLinux_x86_64.deb'
(cd "$dir"; echo 'd5b21c6e21186a58b2c2fd41712a4ef90f9452735931a6b8500e85c5b0913b0b  wechat.deb' | shasum -a 256 -c -)
"$docker" --context desktop-linux build --platform linux/amd64 -t wxwindowkit/live:4.0 "$dir"
