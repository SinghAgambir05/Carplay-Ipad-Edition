# Prebuilt app

`CarLinkPad-1.0.0-unsigned.ipa` — the iOS 12.0+ iPad receiver, compiled in CI on macOS with Xcode 16.4
(arm64, MinimumOSVersion 12.0). **Unsigned on purpose**: sideload it and your tool signs it.

## Sideload (free Apple ID, no jailbreak)

1. Download `CarLinkPad-1.0.0-unsigned.ipa`.
2. Open [Sideloadly](https://sideloadly.io) (or AltStore), plug in the iPad, drop in the `.ipa`, enter your free Apple ID, Start.
3. On the iPad: **Settings → General → VPN & Device Management** → trust your developer certificate.
4. A free-ID signature lasts 7 days — enable **Automatic App Refresh**.

No MFi keys are bundled, so benchmark 60fps with **Developer Loopback / Direct TCP test mode** (no credentials),
or add your own `certificate.p7b` / `leaf.cer` / `private.x963` and rebuild to pair. Full steps in [../docs/BUILDING.md](../docs/BUILDING.md).
