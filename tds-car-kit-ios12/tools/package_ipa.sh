#!/bin/bash
# Builds an unsigned Release TDSCarKit.app for iOS 12+ and wraps it as build/TDSCarKit.ipa for Sideloadly.
# Run on macOS with Xcode 16.x after: ruby generate_project.rb
set -euo pipefail
cd "$(dirname "$0")/.."
rm -rf build
xcodebuild -project TDSCarKitReceiver.xcodeproj -scheme TDSCarKitReceiver -configuration Release \
  -sdk iphoneos -derivedDataPath build/DerivedData -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" ENABLE_BITCODE=NO clean build
APP=$(find build/DerivedData/Build/Products/Release-iphoneos -maxdepth 1 -name '*.app' | head -1)
[ -n "$APP" ] || { echo "no .app produced"; exit 1; }
mkdir -p build/Payload && cp -R "$APP" build/Payload/
(cd build && zip -qry TDSCarKit.ipa Payload) && rm -rf build/Payload
echo "built build/TDSCarKit.ipa ($(du -h build/TDSCarKit.ipa | cut -f1), unsigned)"
