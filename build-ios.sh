#!/bin/zsh
set -eu
cd "${0:A:h}"
mode="${1:-sim}"
if [[ $mode != sim && $mode != dev ]]; then
    echo 'Usage: zsh build-ios.sh [sim|dev]' >&2
    exit 2
fi
mkdir -p Build
bash bootstrap.sh
python3.14 -I Font/make-font.py
if [[ ! -f host/compile_commands.json || ! -f host/qemu-system-arm-unsigned ]]; then
    zsh build-host.sh
fi
python3 patch.py
python3 cross.py "$mode" >"Build/compile-$mode.log" 2>&1 || { tail -20 "Build/compile-$mode.log"; exit 1; }
swift Icon.swift
xcodegen generate
sdk=iphonesimulator
dest="generic/platform=iOS Simulator"
if [[ $mode == dev ]]; then sdk=iphoneos; dest="generic/platform=iOS"; fi
xcodebuild -quiet -scheme TFTLab -project TFTLab.xcodeproj -sdk "$sdk" -destination "$dest" -configuration Release -derivedDataPath "Build/Derived-$mode" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= build
app="Build/Derived-$mode/Build/Products/Release-$sdk/TFTLab.app"
python3 Tests/check-package.py "$app"
if [[ $mode == sim ]]; then
    codesign --force --sign - "$app"
    echo "$app"
else
    staging=$(mktemp -d "$PWD/Build/pkg.XXXXXX")
    trap 'rm -rf "$staging"' EXIT
    mkdir "$staging/Payload"
    ditto --norsrc "$app" "$staging/Payload/TFTLab.app"
    # Remove local object paths and symbols from the unsigned copy only.
    xcrun strip -S -x "$staging/Payload/TFTLab.app/TFTLab"
    python3 Tests/check-package.py "$staging/Payload/TFTLab.app"
    (cd "$staging"; /usr/bin/zip -q -r -X app.zip Payload)
    mv -f "$staging/app.zip" Build/NinebotQEMU-iOS-unsigned.ipa
    echo 'Build/NinebotQEMU-iOS-unsigned.ipa'
fi
