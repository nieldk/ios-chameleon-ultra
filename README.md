# ios-chameleon-ultra

SwiftUI port of harbour-chameleon-ultra. BLE only.

## Build
Push to GitHub. The `ipa` workflow runs the tests and uploads `ChameleonUltra-unsigned.ipa`.
Sign and install it with AltStore or Sideloadly.

On a Mac: `brew install xcodegen && xcodegen && open ChameleonUltra.xcodeproj`

## Status
Stage 1: connect, demo device, device info, slots (type, enable, nick, active),
EM410x emu ID, scan HF14A / EM410x / HID Prox / Viking.

## Remaining, by SFOS page
| Stage | Pages |
|---|---|
| 2 | LfScan (all protocols, T55xx), LfEmu, LfHitag2, Emulator, MfuNtag, Settings |
| 3 | MfcDump, HfAttacks, Hf14a4, HfDes, HfExtras, CopyToSlot |
| 4 | Passport, Rejsekort, Advanced, Standalone, Gdb, Logic, DebugLog |
| 5 | FirmwareUpdate (BLE DFU), Pebble bridge (to be checked against iOS BLE limits) |

## Platform differences
- No USB serial, so no USB transport, USB DFU or UF2 copy.
- No subprocesses: mfkey32v2, mfkey64 and nested must be linked in (stage 3).
- crapto1 is GPL-2.0-or-later.
