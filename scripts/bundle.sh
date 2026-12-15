#!/bin/sh
# Sourced by both macOS builds. Only a verified, complete bundle may replace
# an existing installation. Both paths are on the same filesystem.
cleanup_staging() {
    if [ -n "${staging:-}" ] && [ -d "$staging" ] && [ ! -d "$staging/original" ]; then
        rm -rf "$staging"
    fi
}

prepare_bundle() {
    installed=$1
    expected=$2
    [ ! -L "$installed" ] && [ ! -L .build ] || { echo '构建路径不应为符号链接。' >&2; return 1; }
    mkdir -p .build
    staging=$(mktemp -d "$PWD/.build/${installed%.app}.XXXXXXXX")
    trap cleanup_staging EXIT
    bundle="$staging/$installed"
    mkdir -p "$bundle/Contents/MacOS"
}

install_bundle() {
    /usr/bin/codesign -s - --force --identifier "$expected" "$bundle"
    /usr/bin/codesign --verify --strict "$bundle"
    if [ -e "$installed" ]; then
        [ ! -L "$installed" ] && [ -d "$installed" ] &&
          [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$installed/Contents/Info.plist")" = "$expected" ] ||
          { echo '同名应用身份不符，保留原文件。' >&2; return 1; }
        mv "$installed" "$staging/original"
    fi
    if ! mv "$bundle" "$installed"; then
        if [ -d "$staging/original" ] && [ ! -e "$installed" ]; then mv "$staging/original" "$installed"; fi
        return 1
    fi
    if [ -d "$staging/original" ]; then
        echo "原版本保留在 $staging/original"
    else
        rmdir "$staging"
    fi
    staging=""
}
