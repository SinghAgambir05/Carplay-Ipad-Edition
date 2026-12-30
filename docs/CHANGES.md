# Architectural changes for the no-hardware, Sideloadly pivot

Summary of what changed from the earlier dongle/Pi-oriented plan to the iPad-receiver +
iPhone-companion-over-Bonjour architecture, all within the public iOS 12.0 SDK.

1. **No external hardware in the data path.** Removed the Carlinkit-dongle / Raspberry-Pi framing as the
   intended source. The receiver now expects an iPhone-companion-style sender over local Wi-Fi + Bonjour.
   The Direct TCP H.264 test mode (raw 60fps over TCP) stays, for benchmarking with `ffmpeg` and no companion.

2. **Strictly public APIs, no jailbreak.** Audited the receiver and shared core: no SwiftUI, Combine,
   async/await, SceneDelegate, or SF Symbols. The one iOS 13 symbol (`UISegmentedControl.selectedSegmentTintColor`)
   is behind `#available(iOS 13.0, *)`. All crypto is hand-written (SRP, Curve25519/Ed25519, ChaCha20-Poly1305)
   because CryptoKit needs iOS 13. Networking is `Network.framework`, introduced in iOS 12.

3. **Sideloadly / free Apple ID packaging.** Deployment target iOS 12.0, `arm64`, `ENABLE_BITCODE=NO`,
   empty entitlements (no Push, iCloud, Apple Pay or CarPlay entitlements that break free-tier provisioning),
   `AppDelegate` + `UIWindow` (no scene manifest in `Info.plist`). A Ruby generator produces the `.xcodeproj`;
   `tools/package_ipa.sh` archives unsigned with `CODE_SIGNING_ALLOWED=NO` and wraps a Sideloadly-ready `.ipa`.

4. **Identity loader.** Credentials now load from the bundle `Identity/` folder (`certificate.p7b`, `leaf.cer`,
   `private.x963`), copied at build time from `.local/Identity/` (or `TDS_IDENTITY_DIR`). The dashboard reports
   clearly when files are missing, and test mode needs none.

5. **Video, audio, touch unchanged in intent, confirmed iOS-12-safe.** Zero-copy
   NAL → `CMBlockBuffer` → `CMSampleBuffer` → `AVSampleBufferDisplayLayer` with
   `kCMSampleAttachmentKey_DisplayImmediately`; recovery on `.failed` / failed-to-decode notification;
   `TCP_NODELAY` on every socket; default 1280×720@60 with 1024×600 fallback (1366×768 also offered);
   `AVAudioEngine` media/navigation/mic; aspect-fit touch → HID; landscape lock; idle timer disabled while
   connected; telemetry HUD (FPS, dropped, bitrate, RAM).

## The boundary that no refactor removes

An iPhone companion that makes iOS emit the **real Apple CarPlay UI** requires private CoreAccessories APIs
(as tds-car-kit documents). That is not part of this public-API receiver. What a fully public-API sender can
stream is its own content, not the system CarPlay interface. The receiver, the Direct TCP test mode and the
reference Python sender are all public-API and work today.
