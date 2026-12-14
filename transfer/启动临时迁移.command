#!/bin/sh
set -eu
cd "$(dirname "$0")"
printf '%s\n' '将临时在本机 Wi-Fi 地址打开一个 WireGuard UDP 端口，限一部手机和独立微信 TCP 8015。60 分钟后自动停止。'
printf '仅在可信网络中使用。输入 YES 开始，其他输入退出。 '
read -r response
[ "$response" = YES ] || exit 0
exec ./transferctl start
