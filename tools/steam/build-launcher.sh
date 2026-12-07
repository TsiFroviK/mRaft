#!/bin/sh
set -eu
app=$1
arch=$2
case "$arch" in arm64|x86_64) ;; *) echo "Unsupported Mac architecture: $arch" >&2; exit 1 ;; esac
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
engine="$app/Contents/Frameworks/UnityPlayer.dylib"
test "$(cat "$app/Contents/MacOS/steam_appid.txt")" = 648800
/usr/bin/xcrun clang++ -std=c++11 -Os -mmacosx-version-min=11.0 -arch "$arch" \
    "$here/launcher.cpp" "$engine" -o "$app/Contents/MacOS/Raft"
