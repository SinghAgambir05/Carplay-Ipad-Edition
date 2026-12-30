#!/bin/sh
# Compiles tds-car-kit's REAL crypto Core against the iOS-12 CryptoKit shim and runs round-trip checks.
# Proves the shim behaves like CryptoKit. Needs swiftc + libssl-dev (OpenSSL) on Linux.
# Run from anywhere: it resolves paths relative to the fork directory.
set -e
fork=$(cd "$(dirname "$0")/../.." && pwd)
cd "$fork"
# AccessoryIdentity (SecKey/SecCertificate) and MFiSAP (CommonCrypto AES-CTR C) are iOS-only; the shim
# covers the crypto the AirPlay receiver path uses. shortcut: add those if a Linux check needs them.
find Sources/TDSCarKitCore -name '*.swift' ! -name 'AccessoryIdentity.swift' ! -name 'MFiSAP.swift' -print0 \
  | xargs -0 swiftc -swift-version 5 -I Tests/linux -lcrypto -o /tmp/tdsfork_run Tests/linux/main.swift
/tmp/tdsfork_run
