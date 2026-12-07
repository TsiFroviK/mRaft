#!/bin/sh
set -eu

die() { printf '%s\n' "$*" >&2; exit 1; }

[ "$#" -le 1 ] || die 'Usage: sh build-dmg.sh [vX.Y.Z]'
tag=${1-}
if [ "$#" -eq 1 ]; then
    case "$tag" in ''|*[!v0-9.]*) die 'Expected a stable release tag, for example v1.2.3.' ;; esac
    printf '%s\n' "$tag" | LC_ALL=C grep -Eq '^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' ||
        die 'Expected a stable release tag, for example v1.2.3.'
fi
[ "$(uname -s)" = Darwin ] || die 'Disk images must be built on macOS.'

root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
out="$root/dist"
name='mRaft Builder.app'
bundle="$out/$name"
image="$out/mRaft-Builder-universal.dmg"
[ ! -e "$image" ] && [ ! -L "$image" ] || die "Output already exists: $image"
if [ ! -e "$bundle" ] && [ ! -L "$bundle" ]; then
    /bin/sh "$root/build-gui.sh"
fi
[ -d "$bundle" ] && [ ! -L "$bundle" ] || die "Expected an application bundle at $bundle"

work=$(mktemp -d "$out/.mraft-dmg.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
stage="$work/volume"
mkdir "$stage"
/usr/bin/ditto "$bundle" "$stage/$name"
plist="$stage/$name/Contents/Info.plist"
if [ -n "$tag" ]; then
    version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")
    [ "v$version" = "$tag" ] || die "Builder version $version does not match $tag"
fi
/usr/bin/codesign --verify --deep --strict --all-architectures "$stage/$name"
executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")
/usr/bin/lipo "$stage/$name/Contents/MacOS/$executable" -verify_arch arm64 x86_64
ln -s /Applications "$stage/Applications"

/usr/bin/hdiutil create -quiet -fs HFS+ -format UDZO -imagekey zlib-level=9 \
    -volname 'mRaft Builder' -srcfolder "$stage" "$work/release.dmg"
/usr/bin/hdiutil verify -quiet "$work/release.dmg"
# Publish on the same volume. RENAME_EXCL also protects against concurrent builds.
/usr/bin/python3 - "$work/release.dmg" "$image" <<'PY'
import ctypes
import os
import sys

libc = ctypes.CDLL(None, use_errno=True)
if libc.renamex_np(os.fsencode(sys.argv[1]), os.fsencode(sys.argv[2]), 4):
    err = ctypes.get_errno()
    raise OSError(err, os.strerror(err), sys.argv[2])
PY
printf '%s\n' "$image"
