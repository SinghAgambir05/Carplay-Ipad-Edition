# CarPlay iPad Edition (CarLinkPad)

Turn an old iPad (iOS 12.0+, A7/A8, 1 GB RAM) into a wireless CarPlay-style **display**:
a native UIKit + Swift 5 receiver that takes an H.264 video stream, PCM audio and touch
over local 5 GHz Wi-Fi, decodes video in hardware with zero CPU frame copies, and sends
touches back as HID reports. Built to sideload with a **free Apple ID** (Sideloadly / AltStore),
no jailbreak, no dongle, no Raspberry Pi, no external server.

Architecture follows the iPad-receiver + iPhone-companion-over-Bonjour pattern of
[`thomasdye12/tds-car-kit`](https://github.com/thomasdye12/tds-car-kit). No code is copied from it;
all code here is original.

## What works today, and the honest limit

| Piece | Status |
|---|---|
| iPad receiver (video, audio, touch, pairing, UI) | **100% public iOS 12.0 SDK APIs**, sideloadable on a free Apple ID |
| Direct TCP H.264 test mode (benchmark 60fps now, no companion) | Included — stream from any Mac/PC with `ffmpeg` |
| Reference sender + pairing client (`tools/carlink_client.py`) | Included — drives the whole protocol for testing |
| An iPhone companion that emits the **real Apple CarPlay UI** | **Needs private CoreAccessories APIs on the iPhone** |

The last row is the catch worth stating plainly: iOS exposes no public API for an app to make the
system hand over its CarPlay interface. tds-car-kit does it with private CoreAccessories APIs on the
iPhone — which is why that project can't ship on the App Store. This repo is the **receiver** (public
API, sideloadable) plus a reference sender you can benchmark with. A companion that produces genuine
CarPlay UI is a separate iPhone target that would require those private APIs.

## Benchmark 60fps in five minutes (no companion, no credentials)

1. Build and sideload the app (see [docs/BUILDING.md](docs/BUILDING.md)), or run the receiver in the simulator path via tests.
2. On the iPad dashboard, turn on **Developer Loopback**. The screen shows the iPad's IP and an exact `ffmpeg` command.
3a. Tap **Start local 60 fps feed** to benchmark the hardware decoder with a feed the iPad generates itself, or
3b. From a Mac/PC on the same 5 GHz Wi-Fi, run the shown `ffmpeg` command (raw H.264 over TCP, port 7004), or
3c. `python3 tools/carlink_client.py <ipad-ip> --no-auth --preset 720p60` to drive the full framed path.
4. Triple-tap the top-right corner for the telemetry HUD: FPS, dropped frames, resyncs, bitrate, memory, touch latency.

For the paired path, `python3 tools/carlink_client.py <ipad-ip> --pin <PIN-on-screen> --tone --mic mic.raw`.

## Layout

| Folder | Contents |
|---|---|
| `CarLinkPad/Auth/` | SRP-6a, Curve25519/Ed25519, ChaCha20-Poly1305, HAP pair-setup/verify, iAP2 accessory auth, identity loaders — all written out (no CryptoKit, which needs iOS 13) |
| `CarLinkPad/Video/` | `AVSampleBufferDisplayLayer` zero-copy decoder, H.264 Annex-B/AVCC parsing, on-device test-feed encoder, telemetry |
| `CarLinkPad/Network/` | `Network.framework` listeners (TCP_NODELAY), RTSP engine, stream framing, Bonjour, Wi-Fi monitor |
| `CarLinkPad/Audio/` | `AVAudioEngine` media + navigation mixers with ducking, 16 kHz mic capture |
| `CarLinkPad/Input/` | touch → aspect-fit mapping → HID touch reports |
| `CarLinkPad/UI/`, `CarLinkPad/App/` | dark car-mode dashboard, full-screen display, app delegate (no SceneDelegate) |
| `Tests/` | core + end-to-end tests that run on Linux in CI (no iOS SDK needed) |
| `tools/` | reference Python sender, Xcode project generator, `.ipa` packaging |

## Build

See **[docs/BUILDING.md](docs/BUILDING.md)** for the exact `xcodebuild` commands and the Sideloadly steps.
In short: `ruby tools/generate_project.rb` then `bash tools/package_ipa.sh` on macOS with **Xcode 16.x**
(not Xcode 26 — apps it archives fail to launch on iOS 12), giving an unsigned `build/CarLinkPad.ipa` to drop into Sideloadly.

## Tests

`bash Tests/run_core_tests.sh` (needs swiftc, ffmpeg, python3 + `cryptography`). CI runs this on every push,
and separately compiles the full iPad app against the iOS SDK on a macOS runner.
