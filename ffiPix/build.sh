#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
ffi=libffi-3.4.8.tar.gz
pix=pixman-0.46.4.tar.gz
fetch_archive() {
  if [[ ! -f "$1" ]]; then
    curl -fLsS --retry 2 --retry-all-errors --connect-timeout 20 --max-time 180 "$2" -o "$1.partial"
    mv "$1.partial" "$1"
  fi
}
fetch_archive "$ffi" "https://github.com/libffi/libffi/releases/download/v3.4.8/$ffi"
fetch_archive "$pix" "https://cairographics.org/releases/$pix"
shasum -a 256 -c <<'EOF'
bc9842a18898bfacb0ed1252c4febcc7e78fa139fd27fdc7a3e30d9d9356119b  libffi-3.4.8.tar.gz
d09c44ebc3bd5bee7021c79f922fe8fb2fb57f7320f55e97ff9914d2346a591c  pixman-0.46.4.tar.gz
EOF
if [[ ${1:-} == --sources-only ]]; then exit 0; fi
for f in "$ffi" "$pix"; do
  if [ ! -d "${f%.tar.gz}" ]; then tar -xzf "$f"; fi
done
if [ $# -eq 0 ]; then set -- sim dev; fi
for target in "$@"; do
  ./build-ffi.sh "$target"
  ./build-pix.sh "$target"
  ./verify.sh "$target"
done
