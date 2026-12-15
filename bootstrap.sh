#!/bin/bash
# Fetch verified source inputs and optionally build the iOS libraries.
# TFT_CACHE=/absolute/path reuses an offline tree. See DEPENDENCIES.md.
set -euo pipefail
cd "$(dirname "$0")"
case "${1:-}" in
    ""|--sources-only) ;;
    *) echo "Usage: bash bootstrap.sh [--sources-only]" >&2; exit 2 ;;
esac
qemu=3ad5c25afdfe5f385bbb6c9a857be0ac85e7bc69
mkdir -p Build
stage=$(mktemp -d "$PWD/Build/deps.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
die() { echo "$*" >&2; exit 1; }

# Export from pinned Git objects, ignoring changes in local worktrees.
# The detached source tree has no remote or VCS history.
export_tree() {
    local url=$1 rev=$2 rel=$3 dst=$4 repo mirror
    if [[ -n ${TFT_CACHE:-} ]]; then
        repo="$TFT_CACHE/$rel"
    else
        repo="$stage/repo-$(basename "$rel")"
        git init -q --bare "$repo"
        # QEMU mirrors its Meson dependencies on GitHub. Use the
        # exact same pinned object, falling back to the wrap's origin.
        mirror=$url
        if [[ $url == https://gitlab.com/qemu-project/* ]]; then
            mirror="https://github.com/qemu/${url##*/}"
        fi
        echo "Fetching $rel at $rev"
        if ! git -C "$repo" fetch --quiet --no-tags --depth=1 "$mirror" "$rev"; then
            git -C "$repo" fetch --quiet --no-tags --depth=1 "$url" "$rev"
        fi
    fi
    [[ $(git -C "$repo" rev-parse --verify "$rev^{commit}") == "$rev" ]] || die "Missing source commit $rev for $rel"
    mkdir -p "$dst"
    if [[ $rel == QEMU-src ]]; then
        git -C "$repo" archive "$rev" -- . ':(exclude)pc-bios' | tar -xf - -C "$dst"
        git -C "$repo" archive "$rev" -- pc-bios/{README,qemu.rsrc,qemu_logo.svg,optionrom/Makefile,s390-ccw/Makefile,vof/Makefile} | tar -xf - -C "$dst"
        printf '%s\n' 'roms = []' 'keymap_targets = []' > "$dst/pc-bios/meson.build"
    else
        git -C "$repo" archive "$rev" | tar -xf - -C "$dst"
    fi
}

if [[ ! -e QEMU-src ]]; then
    tree="$stage/QEMU-src"
    export_tree https://github.com/Margele/qemu.git "$qemu" QEMU-src "$tree"
    # QEMU pins the four Meson subprojects in the same commit.
    for name in dtc keycodemapdb berkeley-softfloat-3 berkeley-testfloat-3; do
        wrap="$tree/subprojects/$name.wrap"
        url=$(sed -n 's/^url = //p' "$wrap")
        rev=$(sed -n 's/^revision = //p' "$wrap")
        sub="$tree/subprojects/$name"
        export_tree "$url" "$rev" "QEMU-src/subprojects/$name" "$sub"
        if [[ $name == berkeley-* ]]; then
            cp "$tree/subprojects/packagefiles/$name"/meson* "$sub/"
        fi
    done
    echo "$qemu" > "$tree/.tft-source"
    mv "$tree" QEMU-src
elif [[ ! -f QEMU-src/.tft-source || $(cat QEMU-src/.tft-source) != "$qemu" ]]; then
    die "QEMU-src is an existing or different source tree. Move it aside before bootstrapping."
fi

if [[ -n ${TFT_CACHE:-} ]]; then
    if [[ ! -f glib/glib.tar.xz && ! -f glib/glib-github.tar.gz ]]; then
        archive=glib.tar.xz
        [[ -f "$TFT_CACHE/glib/$archive" ]] || archive=glib-github.tar.gz
        cp "$TFT_CACHE/glib/$archive" "glib/$archive"
    fi
    for file in ffiPix/{libffi-3.4.8,pixman-0.46.4}.tar.gz glib/{pcre2.tar.bz2,intl.tar.gz}; do
        [[ -f $file ]] || cp "$TFT_CACHE/$file" "$file"
    done
fi
bash ffiPix/build.sh --sources-only
bash glib/rebuild.sh --sources-only
if [[ ${1:-} == --sources-only ]]; then exit 0; fi

ready() {
    for file in "$@"; do
        [[ -s "deps/dev/$file" && -s "deps/sim/$file" ]] || return 1
    done
}
ready lib/libffi.a lib/libpixman-1.a include/ffi.h include/pixman-1/pixman.h || bash ffiPix/build.sh
ready lib/libglib-2.0.a lib/libgmodule-2.0.a lib/libintl.a lib/libpcre2-8.a include/glib-2.0/glib.h lib/glib-2.0/include/glibconfig.h || bash glib/rebuild.sh
