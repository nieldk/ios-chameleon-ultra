# ios-chameleon-ultra

SwiftUI port of harbour-chameleon-ultra. BLE only.

## Build
Push to GitHub. The `ipa` workflow runs the tests and uploads `ChameleonUltra-unsigned.ipa`.
Sign and install it with AltStore or Sideloadly.

On a Mac: `brew install xcodegen && xcodegen && open ChameleonUltra.xcodeproj`

See [BUILDING.md](BUILDING.md) for full prerequisites/build/sign/install steps.

## Status
- Stage 1: connect, demo device, device info, slots.
- Stage 2: LF search, read and clone, T55xx read/write/wipe, Hitag2, EM4x05, LF emulation IDs,
  anti-collision, MIFARE Classic and Ultralight/NTAG emulator memory, settings, HF 14A scan.
- Stage 3: MIFARE Classic reader attacks (darkside, nested, static-nested, hardnested acquire,
  check-keys, single-block read/write, value blocks), raw 14A frames, HF14A/LF sniff capture,
  HF14A-4 static-response table + EMV static capture, MFU/NTAG password (3DES) auth/read/write.
- Stage 4: HF14B scan + CTS dump, ST25TB scan/emulation image, ST25TA (Type 4A) NDEF read/write,
  DESFire (reader auth, emulated-credential blob, info/stats), ICAO 9303 passport BAC/PACE +
  secure-messaging file read, Rejsekort (public Calypso identification file only — the
  balance/trip-history fields are encrypted with Danish-operator keys the device doesn't have),
  and a generic Standalone-mode screen (CMD 7000 series) that covers GDB gateway, Logic
  analyser, DebugLog, NFC canary, relay, ESB, Zigbee, etc. — the firmware exposes every
  standalone mode through the same select/configure/trigger/result surface, so there's one
  screen rather than seven bespoke ones.
- Stage 5: Firmware update via the Nordic Secure DFU bootloader (enter bootloader, then a
  CoreBluetooth DFU client flashes an nrfutil-style `.zip` package).
- Pebble bridge: the phone runs the same localhost HTTP relay (127.0.0.1:8765, token-paired)
  as the Sailfish version's `pebblebridge.cpp`, so the Pebble Classic watch app
  (nieldk/pebble-ChameleonUltra) talks to the Chameleon Ultra through this iOS app over BLE.

## Remaining, by SFOS page
| Stage | Pages |
|---|---|
| 2 (left over) | T55xx detect, LF ADC capture and sniff plot, LF crystal measure |
| 3 (left over) | CopyToSlot, mfkey32v2/mfkey64/nested linked in for offline key recovery from sniffed nonces |
| — | On-device hardware testing: none of this has touched real hardware yet |

## Platform differences
- No USB serial, so no USB transport, USB DFU or UF2 copy.
- No subprocesses: mfkey32v2, mfkey64 and nested must be linked in (stage 3).
- crapto1 is GPL-2.0-or-later.
