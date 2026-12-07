#!/bin/sh
set -eu
if [ "$#" -lt 3 ] || [ "$#" -gt 4 ]; then
    echo "Usage: sh stage.sh WINDOWS_DATA STAGED_MAC_DATA WORK [ARCH]" >&2
    exit 2
fi
# Programs are generated for Metal. The build host's architecture only determines
# which native executable runs the two build-time compilers.
base=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec "${MRAFT_PYTHON:-python3}" -B "$base/convert.py" "$1" "$2" "$3"
