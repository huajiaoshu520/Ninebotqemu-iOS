#!/bin/zsh
set -eu
if (( $# != 1 && $# != 2 && $# != 3 )) || { (( $# == 2 )) && [[ "$2" != --boot ]]; } || [[ ! -f "$1" ]] || { (( $# == 3 )) && [[ ( "$2" != --charge && "$2" != --stock && "$2" != --switch ) || -z "$3" ]]; }; then
    echo 'Usage: zsh smoke.sh /path/to/your-firmware.bin [--boot | --charge|--stock /path/to/screenshots | --switch /path/to/other.bin]' >&2
    exit 2
fi
if (( $# == 3 )) && [[ "$2" == --switch && ! -f "$3" ]]; then
    echo 'Missing second input for --switch' >&2
    exit 2
fi
sourceFile="${1:A}"
previewArgs=()
if (( $# == 2 )); then
    previewArgs=(--boot)
elif (( $# == 3 )); then
    previewArgs=("$2" "${3:A}")
fi
cd "${0:A:h}"
[[ -f Build/sim/libTFT.a ]] || zsh build-ios.sh sim
run=$(mktemp -d "$PWD/Build/test.XXXXXXXX")
trap 'rm -rf "$run"' EXIT
xcrun -sdk iphonesimulator clang -target arm64-apple-ios17.0-simulator -isysroot "$(xcrun -sdk iphonesimulator --show-sdk-path)" -O2 -fobjc-arc -c App/BootCodec.m -o Build/sim/bootcodec.o
xcrun -sdk iphonesimulator swiftc -target arm64-apple-ios17.0-simulator -sdk "$(xcrun -sdk iphonesimulator --show-sdk-path)" -swift-version 5 -O -import-objc-header Native/Bridge.h App/{Engine,Import,NinebotTEA,VirtualBus,PreviewFont}.swift Smoke/main.swift Tests/ChargeSmoke.swift -Xlinker -force_load -Xlinker Build/sim/libTFT.a Build/sim/libqemuutil.a Build/sim/subprojects/dtc/libfdt/libfdt.a -Ldeps/sim/lib -lgmodule-2.0 -lglib-2.0 -lpcre2-8 -lpixman-1 -lffi -lintl -liconv -lz Build/sim/bootcodec.o -framework VideoToolbox -framework CoreMedia -framework CoreVideo -framework CoreFoundation -framework Foundation -Xlinker -dead_strip -o Build/sim/smoke
ctl="${SIMCTL:-$(xcrun --find simctl)}"
"$ctl" spawn "${SIMULATOR_UDID:-booted}" "$PWD/Build/sim/smoke" "$sourceFile" "$PWD/Build/Font/Preview.ttf" "$run" "${previewArgs[@]}"
