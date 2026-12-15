#!/bin/bash
set -euo pipefail
. "$(dirname "$0")/target.sh"
cat > "$1.ini" <<EOF
[binaries]
c = ['$CC','-target','$TARGET','-isysroot','$SYSROOT']
ar = '$AR'
strip = '$STRIP'
pkg-config = '$(command -v pkg-config)'
[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
[properties]
needs_exe_wrapper = true
pkg_config_libdir = ['$P/lib/pkgconfig']
EOF
meson setup --cross-file "$1.ini" --prefix "$P" --libdir lib --default-library static --buildtype release --wrap-mode nodownload -Dtests=disabled -Ddemos=disabled -Dopenmp=disabled -Dgtk=disabled -Dlibpng=disabled -Da64-neon=disabled "pix-$1" pixman-0.46.4
ninja -j4 -C "pix-$1" install
