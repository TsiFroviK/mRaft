#!/bin/sh
set -eu
usage() {
    cat <<'HELP'
sh build.sh --source WINDOWS_RAFT [--arch arm64|x86_64] [--fmod SDK]
            [--library STEAM_LIBRARY | --output PATH/Raft.app]
            [--support MacStandaloneSupport|SUPPORT.pkg] [--editor Unity.app|EDITOR.pkg|unityjit-macos]
FMOD for Unity 2.02.15 can also be supplied via FMOD_UNITY_PACKAGE or placed in ~/Downloads.
FMOD_DOWNLOAD_URL accepts the temporary HTTPS package URL from an authorized FMOD download.
Uses the host architecture and installs to steamapps/common/Raft/Raft.app by default.
Library installs register the original Steam entry and restart Steam if it is running.
--output builds a standalone .app.
HELP
}
die() { printf '%s\n' "$*" >&2; exit 1; }
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
source= arch= output= library= support= editor=
fmod=${FMOD_UNITY_PACKAGE:-}
while [ "$#" -gt 0 ]; do
    case $1 in -h|--help) usage; exit 0 ;; esac
    [ "$#" -ge 2 ] || die "Missing value for $1"
    case $1 in
        --source) source=$2 ;; --arch) arch=$2 ;; --library) library=$2 ;;
        --output) output=$2 ;; --support) support=$2 ;; --editor) editor=$2 ;;
        --fmod) fmod=$2 ;; *) die "Unknown option: $1" ;;
    esac
    shift 2
done
[ "$(uname -s)" = Darwin ] || die 'Build on macOS.'
[ -n "$source" ] && [ -f "$source/Raft.exe" ] || die 'Select the original Windows folder containing Raft.exe.'
source=$(CDPATH= cd -- "$source" && pwd -P)
if [ -z "$arch" ]; then
    if [ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = 1 ]; then arch=arm64
    else arch=$(uname -m)
    fi
fi
case $arch in arm64) unity_arch=arm64 ;; x86_64) unity_arch=x64 ;; *) die 'Choose arm64 or x86_64.' ;; esac
if ! /usr/bin/xcode-select -p >/dev/null 2>&1; then
    /usr/bin/xcode-select --install || true
    die 'Complete the Apple Command Line Tools installation and run the builder again.'
fi
xcrun --find clang >/dev/null 2>&1 || die 'Select Apple Command Line Tools or Xcode with xcode-select.'
if [ -z "$fmod" ]; then fmod="$HOME/Downloads/fmodstudio20215.unitypackage"; fi
if [ ! -f "$fmod" ] && [ ! -d "$fmod" ] && [ -z "${FMOD_DOWNLOAD_URL:-}" ]; then
    die 'Download FMOD for Unity 2.02.15 from https://www.fmod.com/download and select it with --fmod, or supply FMOD_DOWNLOAD_URL.'
fi
if [ -z "$output" ]; then
    if [ -n "$library" ]; then
        output=$(/usr/bin/python3 -B "$root/tools/steam/library.py" path --steam-library "$library")
    else
        output=$(/usr/bin/python3 -B "$root/tools/steam/library.py" path)
    fi
    library=${output%/steamapps/common/Raft/Raft.app}
    [ -d "$library/steamapps" ] || die "Steam library not found: $library"
    mkdir -p "$library/steamapps/common/Raft"
else
    [ -z "$library" ] || die 'Choose either --library or --output.'
fi
case "$output" in *.app) ;; *) die 'Output must end in .app.' ;; esac
parent=$(CDPATH= cd -- "$(dirname -- "$output")" && pwd -P)
output="$parent/$(basename -- "$output")"
[ ! -e "$output" ] && [ ! -L "$output" ] || die "Destination already exists: $output"
case "$parent/" in "$source/Raft_Data/"*) die 'Choose a destination outside Raft_Data.' ;; esac
printf '%s\n' 'Checking Windows Steam build 22312909…'
(cd "$source" && shasum -a 256 --quiet -c "$root/tools/player/windows-22312909.sha256")
work=$(mktemp -d "$parent/.mraft-build.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 130' INT
trap 'exit 143' HUP TERM
mkdir -p "$work/tmp"
export TMPDIR="$work/tmp" PYTHONDONTWRITEBYTECODE=1 CLANG_MODULE_CACHE_PATH="$work/clang-cache"
app="$work/Raft.app"
unity_url=https://download.unity3d.com/download_unity/88f88f591b2e
. "$root/tools/player/dependencies.sh"
if [ ! -f "$fmod" ] && [ ! -d "$fmod" ]; then
    fmod=$work/fmodstudio20215.unitypackage
    fetch "$FMOD_DOWNLOAD_URL" "$fmod"
    verify "$fmod" b157d6e298bed0eb54b9c07246cb4de51ce9de10f850d7dc0c494ccaee664c48
fi
prepare_python
prepare_unity
printf '%s\n' 'Preparing macOS game data, Mono libraries and icon…'
"$MRAFT_PYTHON" "$root/tools/player/content.py" "$source" "$app" "$profile"
"$MRAFT_PYTHON" "$root/tools/paths/prepare.py" "$source" "$app"
"$MRAFT_PYTHON" "$root/tools/audio/install.py" --package "$fmod" --plugins "$contents/Plugins" --arch "$arch"
"$MRAFT_PYTHON" "$root/tools/steam/prepare.py" --source "$source" --app "$app"
"$MRAFT_PYTHON" "$root/tools/party/prepare.py" --source "$source" --app "$app"
sh "$root/tools/player/lz4.sh" "$work/lz4" "$contents/Plugins" "$arch"
printf '%s\n' 'Translating DirectX graphics and compute programs to Metal…'
sh "$root/tools/graphics/stage.sh" "$source/Raft_Data" "$contents/Resources/Data" "$work" "$arch"
sh "$root/tools/steam/build-launcher.sh" "$app" "$arch"
sh "$root/tools/player/sign.sh" "$app" "$arch"
# RENAME_EXCL publishes only a completed bundle and preserves any concurrent install.
"$MRAFT_PYTHON" - "$app" "$output" <<'PY'
import ctypes, os, sys
libc = ctypes.CDLL(None, use_errno=True)
if libc.renamex_np(os.fsencode(sys.argv[1]), os.fsencode(sys.argv[2]), 4):
    error = ctypes.get_errno()
    raise OSError(error, os.strerror(error), sys.argv[2])
PY
printf 'Created %s\n' "$output"
if [ -n "$library" ]; then
    "$MRAFT_PYTHON" "$root/tools/steam/library.py" register --steam-library "$library" \
        --expected-arch "$arch" --restart-steam
fi
