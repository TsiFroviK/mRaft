#!/bin/sh
set -eu

if [ "$(uname -s)" != Darwin ]; then
    echo "Графический сборщик создаётся на macOS." >&2
    exit 1
fi

root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
out="$root/dist"
bundle="$out/mRaft Builder.app"
if [ -e "$bundle" ] || [ -L "$bundle" ]; then
    echo "Файл уже существует. Переместите его перед повторной сборкой: $bundle" >&2
    exit 1
fi
if ! /usr/bin/xcrun --find swiftc >/dev/null 2>&1; then
    echo "Установите инструменты Apple командой xcode-select --install и повторите сборку." >&2
    exit 1
fi
mkdir -p "$out"
work=$(mktemp -d "$out/.mraft-gui.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
contents="$work/mRaft Builder.app/Contents"
recipe="$contents/Resources/Recipe"
mkdir -p "$contents/MacOS" "$recipe"
cp "$root/gui/Info.plist" "$contents/Info.plist"
cp "$root/gui/BuilderIcon.icns" "$contents/Resources/BuilderIcon.icns"
cp "$root/LICENSE" "$contents/Resources/LICENSE"
cp "$root/build.sh" "$recipe/build.sh"
chmod 755 "$recipe/build.sh"
mkdir -p "$recipe/tools"
/usr/bin/rsync -a --exclude='__pycache__' --exclude='*.py[co]' --exclude='.DS_Store' \
    "$root/tools/" "$recipe/tools/"
sdk=$(/usr/bin/xcrun --sdk macosx --show-sdk-path)
for cpu in arm64 x86_64; do
    /usr/bin/xcrun swiftc -O -swift-version 5 -sdk "$sdk" -target "$cpu-apple-macosx11.0" \
        "$root/gui/Builder.swift" "$root/gui/UpdateRelease.swift" "$root/gui/UpdateInstall.swift" \
        -o "$work/builder-$cpu"
done
/usr/bin/lipo -create "$work/builder-arm64" "$work/builder-x86_64" -output "$contents/MacOS/mRaftBuilder"
/usr/bin/codesign --force --sign - "$work/mRaft Builder.app"
/usr/bin/codesign --verify --strict "$work/mRaft Builder.app"
# Publish atomically even if a second build targets the same output directory.
/usr/bin/python3 - "$work/mRaft Builder.app" "$bundle" <<'PY'
import ctypes, os, sys
libc = ctypes.CDLL(None, use_errno=True)
if libc.renamex_np(os.fsencode(sys.argv[1]), os.fsencode(sys.argv[2]), 4):
    err = ctypes.get_errno()
    raise OSError(err, os.strerror(err), sys.argv[2])
PY
printf '%s\n' "$bundle"
