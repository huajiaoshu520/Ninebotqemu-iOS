#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
function fetch_archive() {
 if [[ ! -f "$1" ]]; then
  curl -fLsS --retry 2 --connect-timeout 20 --max-time 180 "$2" -o "$1.partial" || return 1
  mv "$1.partial" "$1"
 fi
}
# The upstream release and GNOME GitHub tag have identical glib and
# gmodule sources. Both archives are pinned. Reuse an existing release.
archive=glib-github.tar.gz
if [[ -f glib.tar.xz ]] || ! fetch_archive "$archive" https://codeload.github.com/GNOME/glib/tar.gz/refs/tags/2.82.5; then
 archive=glib.tar.xz
 fetch_archive "$archive" https://download.gnome.org/sources/glib/2.82/glib-2.82.5.tar.xz
fi
fetch_archive pcre2.tar.bz2 https://github.com/PCRE2Project/pcre2/releases/download/pcre2-10.45/pcre2-10.45.tar.bz2
fetch_archive intl.tar.gz https://codeload.github.com/frida/proxy-libintl/tar.gz/refs/tags/0.4
awk -v glib="$archive" '$2==glib || $2=="pcre2.tar.bz2" || $2=="intl.tar.gz"' sources.sha256 | shasum -a 256 -c -
if [[ ${1:-} == --sources-only ]]; then exit 0; fi
if [[ ! -d glib-2.82.5 ]]; then
 tar xf "$archive"
 cp glib-2.82.5/meson.build meson.orig
fi
if [[ ! -f glib-2.82.5/.tft-subset ]]; then
 python3 - <<'PY'
from pathlib import Path
p=Path("glib-2.82.5/meson.build")
src=Path('meson.orig').read_text().replace("libffi_dep = dependency('libffi', version : '>= 3.0.0')","libffi_dep = declare_dependency()")
# GVDB belongs to GIO. The selected GLib and GModule targets never use it.
src=src.replace("subproject('gvdb')\ngvdb_dep = dependency('gvdb')", "")
# Apple SDK 27 detects pipe2, which is unavailable on the iOS 17 deployment target.
src=src.replace("  'pipe2',", "")
p.write_text(src[:src.index("subdir('gobject')")]+"subdir('gmodule')\nconfigure_file(output : 'config.h', configuration : glib_conf)\n")
PY
 touch glib-2.82.5/.tft-subset
fi
if [[ ! -d glib-2.82.5/subprojects/proxy-libintl ]]; then
 tar xf intl.tar.gz
 mv proxy-libintl-0.4 glib-2.82.5/subprojects/proxy-libintl
fi
if [[ ! -d pcre2-10.45 ]]; then tar xf pcre2.tar.bz2; fi
for a in sim dev; do
 if [[ $a == sim ]]; then t=iphonesimulator; else t=iphoneos; fi
 mkdir -p ../deps/$a/lib/pkgconfig
 prefix=$(cd ../deps/$a && pwd)
 cmake -S pcre2-10.45 -B pcre2-$a -G Ninja -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=$t -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DPCRE2_BUILD_PCRE2GREP=OFF -DPCRE2_BUILD_TESTS=OFF -DBUILD_SHARED_LIBS=OFF -DPCRE2_SUPPORT_JIT=OFF
 ninja -C pcre2-$a -j 5 install
 bash build.sh $a
done
bash verify.sh
