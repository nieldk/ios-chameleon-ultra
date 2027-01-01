# ios-chameleon-ultra

SwiftUI port of harbour-chameleon-ultra. BLE only.

<img src="docs/screenshots/device.png" alt="Device screen showing firmware/git version, chip ID, battery, and the Settings/Firmware Update/Pebble Bridge/Debug Log tool grid" width="300">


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
  full-card dump (HF MIFARE Classic all sectors + LF T55xx all blocks to a file), and a generic
  Standalone-mode screen (CMD 7000 series) that covers Logic analyser, DebugLog, NFC canary,
  relay, ESB, Zigbee, etc. through one select/configure/trigger/result surface, since the
  firmware exposes every mode the same way.
- Stage 5: Firmware update via the Nordic Secure DFU bootloader (enter bootloader, then a
  CoreBluetooth DFU client flashes an nrfutil-style `.zip` package; matches the CLI/Sailfish
  reference implementations' running-CRC/offset checksum and write pacing exactly).
- GDB gateway: a real GDB Remote Serial Protocol client (`ChameleonKit/GdbRsp.swift`) against
  `firmware/utils/gdb_rsp.c` directly — arm/disarm, memory read/write, registers, monitor
  commands, resume/detach — talking RSP over the same BLE link the framed CLI protocol uses,
  with no gdbserver in between. Gets its own screen rather than living in the generic
  Standalone-mode one, since the link briefly speaks a completely different protocol while armed.
- Pebble bridge: the phone runs the same localhost HTTP relay (127.0.0.1:8765, token-paired)
  as the Sailfish version's `pebblebridge.cpp`, so the Pebble Classic watch app
  (nieldk/pebble-ChameleonUltra) talks to the Chameleon Ultra through this iOS app over BLE.

## Remaining, by SFOS page
| Stage | Pages |
|---|---|
| 2 (left over) | T55xx detect |
| 3 (left over) | CopyToSlot |
| 4 (left over) | StandalonePage.qml per-mode decoded UI (Zigbee/ESB/spectrum/canary/relay show raw hex); HfDesPage.qml bruteforce/dictionary/signature engine |
| — | Full ePassport reader (photo, parsed DGs, EF.SOD/CSCA signature chain verification) |

## Hardware-verified
Everything above has been exercised against real hardware, not just CI's unit tests — several
rounds of on-device bug reports (DFU CRC/offset and BLE write pacing, LF sniff/waveform-plot
placement, default MIFARE key length, GDB gateway arm sequencing and disarm timing, reader-mode
switching) have each been root-caused against the firmware source or the CLI/Sailfish reference
clients and fixed, not guessed at. `firmware/` and the CLI (`software/script/chameleon_cmd.py`,
`chameleon_cli_unit.py`, `cli_lf.py`) and Sailfish (`harbour-chameleon-ultra`) sources are the
ground truth whenever this app's behavior is in question.

## Platform differences
- No USB serial, so no USB transport, USB DFU or UF2 copy.
- No subprocesses: mfkey32/mfkey32v2/mfkey64 aren't solved on-device (neither are they in
  Sailfish) — the app produces the nt/nr/ar command lines for the `mfkey32v2`/`mfkey64` CLI
  tools to run on a PC instead.
- crapto1 is GPL-2.0-or-later.

## Distribution
No paid Apple Developer account behind this — see [BUILDING.md](BUILDING.md) for sideloading
via AltStore/Sideloadly with a free Apple ID (what CI's unsigned IPA is built for).
A public App Store listing is unlikely to clear review as-is (MIFARE Classic key-recovery,
HID Prox decode and EMV static-response capture read as access-control-defeating tooling to
Apple's reviewers, whatever the actual use); TestFlight internal testing (your own Apple
Developer Program team, no review) or an EU alternative marketplace such as AltStore PAL
(still needs the same paid developer account for notarization, just not a content review) are
the realistic paths if wider, easier installs are ever wanted.
