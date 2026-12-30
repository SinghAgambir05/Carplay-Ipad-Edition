# Building and sideloading CarLinkPad

No paid Apple Developer account is required. The build produces an **unsigned** `.ipa`; the sideloading
tool signs it with your free Apple ID.

## Requirements

- A Mac with **Xcode 16.x** (16.0–16.4). Do **not** use Xcode 26: apps it archives install but fail to
  launch on iOS 12 devices (Apple dev-forums thread 829511). Xcode 16 is the last version that targets iOS 12 correctly.
- Ruby with the `xcodeproj` gem: `gem install xcodeproj`.
- For sideloading: [Sideloadly](https://sideloadly.io) or AltStore, and a free Apple ID.

## 1. Accessory identity (optional)

The authenticated pairing path needs Apple-issued MFi files. Put them in `.local/Identity/` at the repo root:

```
.local/Identity/certificate.p7b
.local/Identity/leaf.cer
.local/Identity/private.x963
```

`git` ignores that folder. The build copies them into the app bundle's `Identity/` folder. Without them the
app still builds and runs; the dashboard shows the files are missing and you use **Developer Loopback / Direct
TCP test mode**, which needs no credentials. Override the source directory with `TDS_IDENTITY_DIR=/abs/path`.

## 2. Generate the project

```sh
ruby tools/generate_project.rb
```

This writes `CarLinkPad.xcodeproj` with the Sideloadly-friendly settings baked in:
`IPHONEOS_DEPLOYMENT_TARGET = 12.0`, `ARCHS = arm64`, `ENABLE_BITCODE = NO`, `SWIFT_VERSION = 5.0`,
empty entitlements, and an automatic-signing target.

## 3a. One command to an unsigned .ipa

```sh
bash tools/package_ipa.sh
```

Output: `build/CarLinkPad.ipa`. That is the exact sequence below, wrapped up.

## 3b. The xcodebuild commands, spelled out

```sh
# Compile Release for a real device with signing switched off.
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

# Wrap the .app as an .ipa (just a zip with a Payload/ folder).
cd build/DerivedData/Build/Products/Release-iphoneos
mkdir -p Payload
cp -R CarLinkPad.app Payload/
zip -qry ../../../../CarLinkPad.ipa Payload
cd -
```

`build/CarLinkPad.ipa` is unsigned on purpose.

## 4. Sideload

1. Open **Sideloadly**, plug in the iPad, drop in `build/CarLinkPad.ipa`.
2. Enter your free Apple ID. Leave bundle ID as is or set your own.
3. Click **Start**. Sideloadly signs the app (injecting `get-task-allow`, a wildcard app ID and a keychain
   group) and installs it.
4. On the iPad: **Settings → General → VPN & Device Management → trust your developer certificate.**
5. Turn on **Automatic App Refresh** / AltStore's background refresh — a free-ID signature expires after 7 days.

## 5. Run

Dashboard shows the iPad's IP, Bonjour status and a pairing PIN. Put the iPad and the sender on the same
5 GHz Wi-Fi. Benchmark immediately with Developer Loopback (see the main README), or pair a sender with the PIN.
