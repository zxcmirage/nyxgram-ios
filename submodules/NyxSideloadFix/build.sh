#!/bin/bash
# Builds NyxSideloadFix.dylib (arm64, iOS 15+) for injection into an already built IPA.
# Usage: build.sh [output directory]  (macOS with Xcode)
set -euo pipefail
OUT="$(mkdir -p "${1:-build}" && cd "${1:-build}" && pwd)"
cd "$(dirname "$0")"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
xcrun --sdk iphoneos clang -arch arm64 -isysroot "$SDK" -miphoneos-version-min=15.0 \
  -dynamiclib -fno-objc-arc -fmodules -O2 -Wall \
  -install_name @executable_path/Frameworks/NyxSideloadFix.dylib \
  -framework Foundation -framework Security \
  Sources/NyxSideloadFix.m Sources/fishhook.c \
  -o "$OUT/NyxSideloadFix.dylib"
otool -L "$OUT/NyxSideloadFix.dylib"
nm -gU "$OUT/NyxSideloadFix.dylib" || true
file "$OUT/NyxSideloadFix.dylib"
