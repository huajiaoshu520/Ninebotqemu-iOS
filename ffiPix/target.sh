case "$1" in
 sim) SDK=iphonesimulator; TARGET=arm64-apple-ios17.0-simulator;;
 dev) SDK=iphoneos; TARGET=arm64-apple-ios17.0;;
 *) echo 'expected sim/dev'; exit 1;;
esac
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE"
ROOT=$(cd .. && pwd)
P="$ROOT/deps/$1"
SYSROOT=$(xcrun --sdk "$SDK" --show-sdk-path)
CC=$(xcrun --sdk "$SDK" -f clang)
AR=$(xcrun --sdk "$SDK" -f ar)
RANLIB=$(xcrun --sdk "$SDK" -f ranlib)
STRIP=$(xcrun --sdk "$SDK" -f strip)
mkdir -p "$P/lib/pkgconfig" "$P/include"
export PKG_CONFIG_LIBDIR="$P/lib/pkgconfig" PKG_CONFIG_PATH=
