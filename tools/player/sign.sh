#!/bin/sh
set -eu
app=$1
arch=$2
find "$app/Contents/Frameworks" "$app/Contents/Plugins" "$app/Contents/MacOS" -type f -exec sh -ec '
    arch=$1; shift
    for binary do
        file -b "$binary" | grep -q "Mach-O" || continue
        lipo "$binary" -verify_arch "$arch"
        codesign --force --sign - "$binary"
    done
' sh "$arch" {} +
find "$app/Contents/Plugins" -depth -type d -name '*.bundle' -exec codesign --force --sign - {} \;
codesign --force --sign - "$app"
codesign --verify --strict --deep --all-architectures "$app"
