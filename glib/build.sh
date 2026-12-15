#!/bin/bash
set -eu
cd "$(dirname "$0")"
a=$1
if [[ "$a" == sim ]]; then target=arm64-apple-ios17.0-simulator; sdk=iphonesimulator; else target=arm64-apple-ios17.0; sdk=iphoneos; fi
prefix=$(cd ../deps/$a && pwd)
root=$(xcrun --sdk $sdk --show-sdk-path)
cat >cross-$a.ini <<INI
[constants]
flags = ['-target','$target','-isysroot','$root']
[binaries]
c = ['/usr/bin/clang'] + flags
cpp = ['/usr/bin/clang++'] + flags
objc = ['/usr/bin/clang'] + flags
ar = '/usr/bin/ar'
strip = '/usr/bin/strip'
ranlib = '/usr/bin/ranlib'
pkg-config = '$(which pkg-config)'
[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
[properties]
needs_exe_wrapper = true
pkg_config_libdir = '$prefix/lib/pkgconfig'
[built-in options]
c_args = ['-I$prefix/include', '-Wno-error=deprecated-declarations']
c_link_args = ['-L$prefix/lib']
INI
if [[ ! -f glib-$a/build.ninja ]]; then
 meson setup glib-$a glib-2.82.5 --cross-file cross-$a.ini --buildtype=release --default-library=static --prefix=/usr --libdir=lib --wrap-mode=nodownload -Dtests=false -Dinstalled_tests=false -Dselinux=disabled -Dlibmount=disabled -Dnls=disabled -Dxattr=false -Ddocumentation=false -Dman-pages=disabled -Dintrospection=disabled -Dsysprof=disabled -Dlibelf=disabled
fi
ninja -j 5 -C glib-$a glib/libglib-2.0.a gmodule/libgmodule-2.0.a subprojects/proxy-libintl/libintl.a
# Keep Mac build paths out of GLib's runtime constants.
stage="$PWD/glib-$a/stage"
meson install --destdir "$stage" --no-rebuild -C glib-$a --tags devel,runtime
for pc in "$stage"/usr/lib/pkgconfig/*.pc; do
 sed -i '' 's|^prefix=/usr$|prefix=${pcfiledir}/../..|' "$pc"
done
cp -R "$stage/usr/" "$prefix/"
