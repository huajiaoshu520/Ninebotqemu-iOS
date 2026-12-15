#!/bin/zsh
set -eu
cd "${0:A:h}"
printf "CONFIG_BES2003_TFT=y\nCONFIG_CPU_CLUSTER=y\n" > QEMU-src/configs/devices/arm-softmmu/tft.mak
mkdir -p Build host; cd host
../QEMU-src/configure --disable-download --disable-install-blobs --python="$(command -v python3.14)" --target-list=arm-softmmu --disable-docs --without-default-features --without-default-devices --with-devices-arm=tft --enable-tcg --enable-tcg-interpreter --enable-pixman --enable-fdt=internal --disable-werror --disable-debug-info --disable-tools --disable-guest-agent --disable-plugins --disable-slirp --disable-cocoa >../Build/hostconf.log 2>&1
ninja -j8 qemu-system-arm >../Build/hostbuild.log 2>&1
