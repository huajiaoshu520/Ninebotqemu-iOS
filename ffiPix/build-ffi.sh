#!/bin/bash
set -euo pipefail
. "$(dirname "$0")/target.sh"
mkdir -p "ffi-$1"
cd "ffi-$1"
export CC="$CC -target $TARGET -isysroot $SYSROOT" AR RANLIB STRIP
export CFLAGS='-O2 -fPIC' CPP="$CC -E" CXX="$CC -x c++"
sh ../libffi-3.4.8/configure --build="$(sh ../libffi-3.4.8/config.guess)" --host=aarch64-apple-ios --disable-builddir --disable-multi-os-directory --disable-shared --enable-static --disable-docs --prefix="$P" --libdir="$P/lib"
make -j4
make install
