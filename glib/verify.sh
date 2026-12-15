#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
for a in sim dev; do
 if [[ "$a" == sim ]]; then target=arm64-apple-ios17.0-simulator; sdk=iphonesimulator; else target=arm64-apple-ios17.0; sdk=iphoneos; fi
 export PKG_CONFIG_LIBDIR=$PWD/../deps/$a/lib/pkgconfig
 xcrun --sdk $sdk clang -target "$target" -Wl,-all_load verify.c $(pkg-config --cflags --libs --static gmodule-2.0 glib-2.0) -o verify-$a
 xcrun vtool -show-build verify-$a
 otool -L verify-$a
 nm -u verify-$a |grep -E 'fork|exec|spawn|system' || true
done
