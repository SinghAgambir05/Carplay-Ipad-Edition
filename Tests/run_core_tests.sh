#!/bin/sh
# Builds everything that does not need UIKit/AVFoundation and tests it. Works on macOS and Linux.
# Needs: swiftc, python3 with the `cryptography` package, ffmpeg.
set -e
cd "$(dirname "$0")/.."
OUT="${TMPDIR:-/tmp}/carlink-core-tests"
S=CarLinkPad
FLAGS=""
[ "$(uname)" = Linux ] && FLAGS="-I Tests/shim -lcrypto"
swiftc -O -swift-version 5 $FLAGS -o "$OUT" Tests/main.swift \
  $S/Auth/SRP.swift $S/Auth/Curve25519.swift $S/Auth/ChaChaPoly.swift $S/Auth/HAPPairing.swift \
  $S/Auth/AccessoryAuthenticator.swift $S/Video/H264Bitstream.swift $S/Network/DisplayPreset.swift \
  $S/Network/StreamFrame.swift $S/Network/RTSPMessage.swift $S/Network/RTSPEngine.swift \
  $S/Audio/AudioPacket.swift $S/Input/TouchMapping.swift
"$OUT"
python3 Tests/end_to_end.py "$OUT"
