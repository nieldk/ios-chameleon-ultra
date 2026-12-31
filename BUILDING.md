# Building, Signing & Installing

This app has no paid developer account behind it and is distributed as an
**unsigned IPA** built by CI. You sideload it yourself with a free Apple ID.
Bundle ID: `dk.sec1.chameleonultra` · min iOS 16.0.

## Prerequisites

**To just get an IPA (no Mac needed):**
- A GitHub account with access to this repo (push already triggers the build).
- `gh` (GitHub CLI) if you want to pull the artifact from the terminal, or just
  use the Actions tab in a browser.

**To build locally (Mac only — `xcodebuild` requires macOS):**
- macOS with Xcode installed (the CI workflow uses `macos-15`/latest Xcode).
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
  — this repo has no checked-in `.xcodeproj`; it's generated from `project.yml`.
- Swift 5 toolchain (ships with Xcode). `ChameleonKit` itself is pure
  Foundation and also builds/tests with `swift test --package-path ChameleonKit`
  on Linux, if you just want to run the unit tests without Xcode.

**To sign and install the IPA on a device:**
- An iPhone/iPad on iOS 16+, and a free Apple ID (no paid Developer Program
  needed — this app requests no special entitlements beyond Bluetooth).
- One of:
  - **AltStore** (recommended — can auto-resign in the background):
    [altstore.io](https://altstore.io)
  - **Sideloadly**: [sideloadly.io](https://sideloadly.io)
- AltServer/Sideloadly run on a companion Mac, Windows or Linux machine; the
  phone connects to it once over USB (or Wi-Fi for AltStore) to install.

## Building

### Option A — let CI build it (easiest)
Every push to `main` (and manual runs) triggers `.github/workflows/ipa.yml`,
which:
1. Runs `swift test --package-path ChameleonKit`.
2. Generates the Xcode project with `xcodegen`.
3. Builds `Release` for `generic/platform=iOS` with `CODE_SIGNING_ALLOWED=NO`.
4. Zips the `.app` into `ChameleonUltra-unsigned.ipa`.

Grab the result:
```
gh run list --workflow ipa.yml --limit 1
gh run download <run-id> -n ChameleonUltra-unsigned
```
or download it from the run's **Artifacts** section in the GitHub Actions UI.
To trigger a fresh build without pushing: `gh workflow run ipa.yml`.

### Option B — build locally on a Mac
```sh
git clone https://github.com/nieldk/ios-chameleon-ultra.git
cd ios-chameleon-ultra
brew install xcodegen
xcodegen generate
open ChameleonUltra.xcodeproj
```
Then in Xcode: select the `ChameleonUltra` scheme, pick your device (or
"Any iOS Device"), and Product → Build (⌘B), or Product → Archive if you want
Xcode itself to export an IPA. Running tests: ⌘U, or
`swift test --package-path ChameleonKit` from the terminal.

If you just want the same unsigned IPA CI produces:
```sh
xcodebuild -project ChameleonUltra.xcodeproj -scheme ChameleonUltra \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
mkdir Payload
cp -R build/Build/Products/Release-iphoneos/ChameleonUltra.app Payload/
zip -qry ChameleonUltra-unsigned.ipa Payload
```

## Signing

The IPA from CI/Option B above is **unsigned** — iOS won't install it as-is.
Pick one:

### AltStore (recommended)
1. Install [AltServer](https://altstore.io) on a Mac/PC and run it.
2. Plug in your iPhone (or use Wi-Fi sync) → AltServer → "Install AltStore" →
   pick your device → enter your Apple ID when prompted (used only to request
   a free development signing certificate from Apple; nothing is uploaded
   anywhere else).
3. Open **AltStore** on the phone → **My Apps** → **+** → select
   `ChameleonUltra-unsigned.ipa`. AltStore signs it with your Apple ID's free
   certificate and installs it.
4. Keep **AltServer** reachable (same Wi-Fi, or Mac/PC on) roughly once a
   week — free Apple ID certificates expire after 7 days, and AltStore
   auto-refreshes the app in the background when it can reach AltServer.
   A paid Apple Developer account ($99/yr) signs for a full year instead and
   removes the weekly refresh requirement.

### Sideloadly
1. Install [Sideloadly](https://sideloadly.io) on a Mac/PC, plug in the
   phone.
2. Drag `ChameleonUltra-unsigned.ipa` onto the Sideloadly window.
3. Enter your Apple ID (app-specific password if you have 2FA set up for
   it) when prompted — same free signing certificate as above.
4. Click **Start**. It signs and installs over the USB connection.
5. Same 7-day free-certificate expiry applies; re-run Sideloadly (or AltStore)
   to re-sign when it lapses. Sideloadly has no background auto-refresh, so
   you re-do this manually.

Either way, a free Apple ID gets you **3 app IDs and 10 app installs per
7-day rolling window** — plenty for one app on one device.

## Installing

1. After AltStore/Sideloadly reports success, the app icon appears on the
   home screen — but launching it the first time will fail with
   "Untrusted Developer" unless you trust the certificate:
   **Settings → General → VPN & Device Management** (iOS 16/17) or
   **Settings → General → Device Management** → tap your Apple ID under
   "Developer App" → **Trust**.
2. Launch **ChameleonUltra**. On first BLE use it'll prompt for Bluetooth
   permission (`NSBluetoothAlwaysUsageDescription` is already declared) —
   allow it, or the device list will stay empty.
3. Power on your Chameleon Ultra and pull to scan/connect from the Device
   tab. No pairing dialog is expected — it's a plain BLE Nordic UART
   connection, not Classic Bluetooth pairing.
4. If the app later shows as "expired" (greyed-out icon, won't launch):
   the 7-day free signing certificate lapsed — re-sign via AltStore (it may
   do this automatically) or re-run Sideloadly with the same IPA.

No App Store, no TestFlight, no notarization — this is a self-signed,
self-hosted distribution path end to end.
