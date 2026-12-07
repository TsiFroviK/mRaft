#!/bin/sh
set -eu
dir=$1
plugins=$2
arch=$3
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
mkdir -p "$dir" "$plugins"
for file in lz4.c lz4.h LICENSE; do
    curl -fsSL --retry 3 --proto '=https' --proto-redir '=https' "https://raw.githubusercontent.com/lz4/lz4/v1.10.0/lib/$file" -o "$dir/$file"
done
(cd "$dir" && shasum -a 256 -c <<'HASHES'
9396f7de527bc8435de9c7569fb7998e56545a84b4f3c2d808c0235c01774539  lz4.c
26b82efc53d1570f3b54eef02e9c4764c1ad374ff03cac04e2ced5ea4d4c552f  lz4.h
HASHES
)
xcrun clang -O2 -arch "$arch" -mmacosx-version-min=11.0 -dynamiclib \
    -I"$dir" "$here/lz4unity.c" "$dir/lz4.c" \
    -install_name @rpath/liblz4unity.dylib -o "$plugins/liblz4unity.dylib"
cp "$dir/LICENSE" "$plugins/../Resources/LZ4-LICENSE.txt"
mkdir -p "$plugins/../Libraries"
ln -s ../Plugins/liblz4unity.dylib "$plugins/../Libraries/liblz4unity.dylib"
