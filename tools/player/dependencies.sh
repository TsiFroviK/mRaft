# Shared by build.sh. All automatic downloads live in the build's work directory.
fetch() {
    curl --fail --location --silent --show-error --retry 3 --proto '=https' --proto-redir '=https' "$1" -o "$2"
}
verify() {
    actual=$(shasum -a 256 < "$1")
    [ "${actual%% *}" = "$2" ] || die "Unexpected SHA-256 for $1"
}
prepare_python() {
    runtime=
    for candidate in python3 /opt/homebrew/bin/python3.13 /usr/local/bin/python3.13; do
        if "$candidate" -c 'import sys; sys.exit(not (3,10) <= sys.version_info[:2] <= (3,13))' 2>/dev/null; then
            runtime=$candidate
            break
        fi
    done
    if [ -z "$runtime" ]; then
        case $(uname -m) in
            arm64) cpu=aarch64; checksum=4919401e556a2720e2fd75635485ef5a6bb4caedcaa228b49acdd060c1b89f4e ;;
            x86_64) cpu=x86_64; checksum=4d5d672de6a6f2048f875ea0e6b02c9a4a0248d3d57271c740a1b877442552a1 ;;
        esac
        fetch "https://github.com/astral-sh/python-build-standalone/releases/download/20250626/cpython-3.12.11%2B20250626-$cpu-apple-darwin-install_only_stripped.tar.gz" "$work/python.tar.gz"
        verify "$work/python.tar.gz" "$checksum"
        tar -xzf "$work/python.tar.gz" -C "$work"
        runtime=$work/python/bin/python3
    fi
    "$runtime" -m venv "$work/venv"
    MRAFT_PYTHON=$work/venv/bin/python
    export MRAFT_PYTHON
    "$MRAFT_PYTHON" -m pip --disable-pip-version-check install --no-cache-dir --quiet UnityPy==1.25.4 pefile==2024.8.26 Pillow==11.3.0
}
prepare_unity() {
    editor_app=/Applications/Unity/Hub/Editor/2021.3.45f2/Unity.app
    [ -n "$editor" ] || editor=$editor_app
    if [ -z "$support" ]; then
        support="$editor/Contents/PlaybackEngines/MacStandaloneSupport"
        [ -d "$support" ] || support="$work/support.pkg"
        if [ "$support" = "$work/support.pkg" ]; then
            printf '%s\n' 'Downloading Unity Mac Mono support…'
            fetch "$unity_url/MacEditorTargetInstaller/UnitySetup-Mac-Mono-Support-for-Editor-2021.3.45f2.pkg" "$support"
        fi
    fi
    variation="Variations/macos_${unity_arch}_player_nondevelopment_mono/UnityPlayer.app"
    entry=Source/Player/MacPlayer/MacPlayerEntryPoint/Resources/MainMenu.nib
    if [ -f "$support" ]; then
        verify "$support" 316b0f62177e9025e6cecd33c8de6ef10956f4904397c8117d5dbd3203aba825
        mkdir "$work/module"
        tar -xOf "$support" TargetSupport.pkg.tmp/Payload | tar -xf - -C "$work/module" "./$variation" ./MonoBleedingEdge/etc "./$entry"
        support=$work/module
    fi
    contents="$app/Contents"
    [ -f "$support/$variation/Contents/Frameworks/UnityPlayer.dylib" ] || die "Missing official Mac Mono player: $variation"
    LC_ALL=C grep -aFq '2021.3.45f2 (88f88f591b2e)' "$support/$variation/Contents/Frameworks/UnityPlayer.dylib" || die 'Wrong Unity player revision'
    cp -R "$support/$variation" "$app"
    mkdir -p "$contents/MonoBleedingEdge" "$contents/Plugins"
    cp -R "$support/MonoBleedingEdge/etc" "$contents/MonoBleedingEdge/"
    cp -R "$support/$entry" "$contents/Resources/"
    mono=Contents/MonoBleedingEdge/lib/mono/unityjit-macos
    profile="$editor/$mono"
    if [ -f "$editor/mscorlib.dll" ]; then profile=$editor; fi
    if [ ! -f "$profile/mscorlib.dll" ]; then
        if [ -f "$editor" ]; then pkg=$editor
        else
            [ "$editor" = "$editor_app" ] || die "Missing Unity Mono profile in $editor"
            pkg=$work/editor.pkg
            printf '%s\n' 'Downloading Unity Editor package for its macOS Mono assemblies…'
            fetch "$unity_url/MacEditorInstallerArm64/Unity-2021.3.45f2.pkg" "$pkg"
        fi
        verify "$pkg" 95188e762baac9d52867eec42d6e9b5c90ff39abaaf83bc199ec4a7e1dca1699
        mkdir "$work/profile"
        tar -xOf "$pkg" Unity.pkg.tmp/Payload | tar -xf - -C "$work/profile" "./Unity/Unity.app/$mono"
        profile="$work/profile/Unity/Unity.app/$mono"
    fi
}
