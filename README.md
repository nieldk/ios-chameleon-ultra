# ios-chameleon-ultra

SwiftUI port of harbour-chameleon-ultra. BLE only.

## Build
Push to GitHub. The `ipa` workflow runs the tests and uploads `ChameleonUltra-unsigned.ipa`.
Sign and install it with AltStore or Sideloadly.

On a Mac: `brew install xcodegen && xcodegen && open ChameleonUltra.xcodeproj`

## Status
- Stage 1: connect, demo device, device info, slots.
- Stage 2: LF search, read and clone, T55xx read/write/wipe, Hitag2, EM4x05, LF emulation IDs,
  anti-collision, MIFARE Classic and Ultralight/NTAG emulator memory, settings, HF 14A scan.

## Remaining, by SFOS page
| Stage | Pages |
|---|---|
| 2 (left over) | T55xx detect, LF ADC capture and sniff plot, LF crystal measure |
| 3 | MfcDump, HfAttacks, Hf14a4, HfDes, HfExtras, CopyToSlot, rest of HfScan |
| 4 | Passport, Rejsekort, Advanced, Standalone, Gdb, Logic, DebugLog |
| 5 | FirmwareUpdate (BLE DFU), Pebble bridge (to be checked against iOS BLE limits) |

## Platform differences
- No USB serial, so no USB transport, USB DFU or UF2 copy.
- No subprocesses: mfkey32v2, mfkey64 and nested must be linked in (stage 3).
- crapto1 is GPL-2.0-or-later.
