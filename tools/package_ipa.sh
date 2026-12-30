#!/bin/bash
# Builds a Release, unsigned arm64 CarLinkPad.app and wraps it as build/CarLinkPad.ipa for Sideloadly.
# No paid Apple Developer account is needed: signing is left to the sideloading tool.
# Run on macOS with Xcode after: ruby tools/generate_project.rb
set -euo pipefail
cd "$(dirname "$0")/.."
rm -rf build
xcodebuild \
  -project CarLinkPad.xcodeproj \
  -scheme CarLinkPad \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath build/DerivedData \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  ENABLE_BITCODE=NO \
  clean build
APP=$(find build/DerivedData/Build/Products/Release-iphoneos -maxdepth 1 -name '*.app' | head -1)
[ -n "$APP" ] || { echo "no .app produced"; exit 1; }
mkdir -p build/Payload
cp -R "$APP" build/Payload/
(cd build && zip -qry CarLinkPad.ipa Payload)
rm -rf build/Payload
echo "built build/CarLinkPad.ipa ($(du -h build/CarLinkPad.ipa | cut -f1), unsigned — sign it in Sideloadly)"
