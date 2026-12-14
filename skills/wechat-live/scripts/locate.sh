#!/bin/sh
# Resolve a checkout only. No app launch, Docker access, or state changes.
set -eu

probe() {
    [ -n "$1" ] && [ -d "$1" ] || return 1
    (
        CDPATH='' cd -P -- "$1" 2>/dev/null || exit 1
        [ -x ./wxlive ] && [ -f ./mac/Info.plist ] && [ -f ./linux/transport.c ] || exit 1
        grep -Fq '<string>local.wxwindowkit.live</string>' ./mac/Info.plist || exit 1
        pwd -P
    )
}
if [ -n "${WECHAT_LIVE_HOME:-}" ]; then
    probe "$WECHAT_LIVE_HOME" && exit 0
    echo 'WECHAT_LIVE_HOME 未指向完整的 WeChatLive 项目。' >&2
    exit 1
fi

here=$(CDPATH='' cd -P -- "$(dirname "$0")" && pwd -P)
for dir in "$here/../../.." "$HOME/Developer/Projects/WeChatWindowKit/live" \
           "$HOME/Developer/Projects/WeChatLive" "$HOME/WeChatLive" "$PWD"; do
    probe "$dir" && exit 0
done
echo '未找到 WeChatLive。请用 WECHAT_LIVE_HOME 指定可信项目根目录。' >&2
exit 1
