# TDS Car Kit — iOS 12.5.7 receiver backport

A fork of [thomasdye12/tds-car-kit](https://github.com/thomasdye12/tds-car-kit) whose **iPad receiver**
builds and runs on **iPadOS 12.0+** (tested target: 12.5.7, A7/A8), so an old iPad can be the CarPlay
screen for an iPhone running the original TDS Car Kit companion. **GPL-3.0-or-later**, like the upstream —
this fork is a derivative work and stays GPL.

## What changed from upstream (which targets iOS 16.4)

- **CryptoKit → iOS 12.** CryptoKit needs iOS 13. `Sources/TDSCarKitCore/CryptoKitShim.swift` re-exposes exactly
  the surface the Core uses (`SHA256/512`, `HKDF`, `ChaChaPoly`, `Curve25519` key-agreement + signing,
  `SymmetricKey`), backed by CommonCrypto and vendored, RFC-verified X25519/Ed25519/ChaCha20-Poly1305.
  The upstream crypto files are otherwise unchanged. The one AES-CTR routine was already CommonCrypto C and
  works as-is on iOS 12.
- **UI/lifecycle → iOS 12.** The upstream `ReceiverViewController` (818 lines) and `WelcomeViewController` are
  the iPhone-companion UI and use iOS 13–16-only APIs (UIScene, `UIButton.Configuration`, `UIMenu`, SF Symbols,
  sheet presentation). They're replaced by a minimal iOS-12 UIKit receiver screen (`App/ReceiverViewController.swift`)
  and a classic `AppDelegate`/`UIWindow` (no SceneDelegate). The streaming engine (`NativeReceiver` and below)
  is upstream's, unchanged.
- **Receiver-only build.** Sender-only files (`BLEBootstrap`, `SameDeviceProbe`, `CarPlayControlBrowser`,
  `LocalWebDisplay`, and the private-CoreAccessories `DirectAccessoryTransport`) run on the iPhone companion and
  are excluded from this iPad build. They remain in the tree for reference.
- **Direct TCP H.264 test mode** retained: a toggle accepts a raw 60fps Annex-B stream over TCP (port 7010) so
  you can benchmark decoding before pairing — `ffmpeg … -bsf:v h264_metadata=aud=insert -f h264 tcp://IPAD:7010`.
- **Deployment target 12.0, arm64, no bitcode, empty entitlements** — sideloadable with a free Apple ID.

## What is verified, and what is not

- **Verified (CI):** `Tests/linux/run.sh` compiles the *real* Core crypto against the shim and round-trips
  `ControlCipher` and `ScreenStream` plus X25519/Ed25519/HKDF/AEAD, including tamper rejection. The macOS CI job
  compiles the full receiver app against the iOS SDK and produces the unsigned `.ipa`.
- **Not verified:** actual pairing with the upstream iPhone companion and CarPlay rendering on a physical
  12.5.7 iPad — that needs both devices. Treat on-device interop as unconfirmed until you test it.

## Build

`ruby generate_project.rb` then `bash tools/package_ipa.sh` on macOS with **Xcode 16.x** (not 26 — it breaks
iOS 12 launch). Put accessory files in `.local/Identity/` (git-ignored) to enable pairing; test mode needs none.
Sideload the unsigned `.ipa` with Sideloadly and a free Apple ID; re-sign every 7 days.
