#!/bin/bash
set -euo pipefail
. "$(dirname "$0")/target.sh"
pkg-config --modversion libffi pixman-1
"$CC" -target "$TARGET" -isysroot "$SYSROOT" -O2 verify.c $(pkg-config --static --cflags --libs libffi pixman-1) -o "verify-$1"
xcrun vtool -show-build "verify-$1"
otool -L "verify-$1"
