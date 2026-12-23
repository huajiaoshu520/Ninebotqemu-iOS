#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p Build
clang -std=c11 -Wall -Wextra -Werror Tests/BootSettingsTests.c -lz -o Build/boot-settings-check
Build/boot-settings-check
python3.14 -I Font/make-font.py
swiftc -target arm64-apple-macos13.0 App/PreviewFont.swift Tests/PreviewFontTests.swift -o Build/font-check
Build/font-check
swiftc -target arm64-apple-macos13.0 -import-objc-header Native/Bridge.h App/Import.swift App/NinebotTEA.swift Tests/ImportTests.swift -lz -o Build/import-check
Build/import-check "$@"
swiftc -target arm64-apple-macos13.0 -import-objc-header Native/Bridge.h App/Import.swift App/NinebotTEA.swift App/VirtualBus.swift Tests/RideTests.swift -lz -o Build/ride-check
Build/ride-check
