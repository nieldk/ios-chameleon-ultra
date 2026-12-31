import SwiftUI
import ChameleonKit

/// 14B family extras: ST25TB scan/emulation image, ST25TA (Type 4A) NDEF, DESFire reader + credential blob.
struct HfExtrasView: View {
    @EnvironmentObject var model: AppModel
    @State private var output = ""
    @State private var desKeyNoHex = "00"
    @State private var desAlgorithm: DesfireAuthAlgorithm = .aes
    @State private var desKeyHex = String(repeating: "00", count: 16)
    @State private var desAidHex = ""
    @State private var desCredentialHex = ""
    @State private var desProgress = ""
    @State private var ndefWriteHex = ""
    @State private var ndefOffset = "0"
    @State private var st25taConfigStatus = ""
    @State private var stCfgSize = "128"
    @State private var stCfgReadAccess = "00"
    @State private var stCfgWriteAccess = "00"
    @State private var stCfgPwdRead = String(repeating: "00", count: 16)
    @State private var stCfgPwdWrite = String(repeating: "00", count: 16)
    @State private var mfpAddr = "master"
    @State private var mfpKeyHex = String(repeating: "00", count: 16)
    @State private var maTypeHex = "80"
    @State private var maBlock = "0"
    @State private var maKeyHex = String(repeating: "00", count: 6)
    @State private var passiveTimeoutMs = "2000"

    var body: some View {
        Form {
            Section("ST25TB") {
                PrimaryActionButton(title: "Scan ST25TB", systemImage: "antenna.radiowaves.left.and.right", tint: Phreak.cyan) {
                    model.run {
                        let s = try await model.client.st25tbScan()
                        output = "UID \(s.uid.hex) chip 0x\(String(s.chipId, radix: 16)) blocks: " + s.blocks.map(\.hex).joined(separator: " ")
                    }
                }
                PrimaryActionButton(title: "Read Emulation Image (77B)", systemImage: "doc.text", tint: Phreak.cyan) {
                    model.run { output = try await model.client.st25tbGetEmuData().hex }
                }
                PrimaryActionButton(title: "Load Real Card into Current Slot", systemImage: "square.and.arrow.down.on.square", tint: Phreak.amber) {
                    model.run {
                        let r = try await model.client.st25tbLoadToSlot()
                        output = "Loaded into slot \(r.slot + 1): UID \(r.uid.hex), chip ID 0x\(String(r.chipId, radix: 16))"
                    }
                }
            }
            Section("ST25TA (Type 4A / NDEF)") {
                PrimaryActionButton(title: "Get Info", systemImage: "info.circle", tint: Phreak.cyan) {
                    model.run {
                        let i = try await model.client.st25taGetInfo()
                        output = "NDEF size \(i.ndefSize)\nCC \(i.cc.hex)"
                    }
                }
                PrimaryActionButton(title: "Read NDEF (first 64 bytes)", systemImage: "doc.text", tint: Phreak.cyan) {
                    model.run { output = try await model.client.st25taReadNdef(offset: 0, length: 64).hex }
                }
                TextField("Offset", text: $ndefOffset).keyboardType(.numberPad)
                HexField(title: "NDEF bytes to write (hex)", text: $ndefWriteHex)
                PrimaryActionButton(title: "Write NDEF", systemImage: "pencil", tint: Phreak.amber) {
                    model.run {
                        guard let off = Int(ndefOffset), let d = Data(hex: ndefWriteHex), !d.isEmpty else {
                            model.error = "Need a numeric offset and hex bytes"
                            return
                        }
                        try await model.client.st25taWriteNdef(offset: off, data: d)
                        st25taConfigStatus = "Wrote \(d.count) byte(s) at offset \(off)"
                    }
                }
                if !st25taConfigStatus.isEmpty { Text(st25taConfigStatus).font(.footnote).foregroundStyle(.secondary) }
                TextField("NDEF size", text: $stCfgSize).keyboardType(.numberPad)
                HexField(title: "Read access (1 byte hex)", text: $stCfgReadAccess)
                HexField(title: "Write access (1 byte hex)", text: $stCfgWriteAccess)
                HexField(title: "Read password (16 bytes)", text: $stCfgPwdRead)
                HexField(title: "Write password (16 bytes)", text: $stCfgPwdWrite)
                PrimaryActionButton(title: "Set Config", systemImage: "gearshape", tint: Phreak.amber) {
                    model.run {
                        guard let size = UInt16(stCfgSize), let ra = model.bytes(stCfgReadAccess, 1)?.first,
                              let wa = model.bytes(stCfgWriteAccess, 1)?.first,
                              let pr = model.bytes(stCfgPwdRead, 16), let pw = model.bytes(stCfgPwdWrite, 16) else { return }
                        try await model.client.st25taSetConfig(ndefSize: size, readAccess: ra, writeAccess: wa, pwdRead: pr, pwdWrite: pw)
                        st25taConfigStatus = "Config set: size \(size)"
                    }
                }
            }
            Section("ISO14443-B CTS / C-ticket (read-only)") {
                Text("ASK CTS256B/CTS512B ticket, same 14B physical layer as ST25TB. "
                     + "Untested on real hardware upstream -- needs a real ticket to validate the decode.")
                    .font(.footnote).foregroundStyle(.secondary)
                PrimaryActionButton(title: "Dump CTS Ticket", systemImage: "antenna.radiowaves.left.and.right", tint: Phreak.cyan) {
                    model.run {
                        let d = try await model.client.hf14bCtsDump()
                        output = "PC 0x\(String(d.pc, radix: 16)) FC 0x\(String(d.fc, radix: 16))\nUID \(d.uid.hex)\nblocks: "
                            + d.blocks.map(\.hex).joined(separator: " ")
                    }
                }
            }
            if model.info.isUltra {
                Section("MIFARE Plus SL3 personalization (Ultra only, emulated card)") {
                    Text("Writes the three mandatory admin keys then commits SL0 -> SL3. "
                         + "Only effective on a factory-blank MIFARE Plus slot.")
                        .font(.footnote).foregroundStyle(.secondary)
                    PrimaryActionButton(title: "Get Info", systemImage: "info.circle", tint: Phreak.cyan) {
                        model.run {
                            let i = try await model.client.mfplusGetInfo()
                            output = "Level \(i.level) (0=SL0 1=SL1 3=SL3)\nBlocks \(i.blockMax)"
                        }
                    }
                    TextField("Key address (master/config/l3switch/<sector>:a/<sector>:b/hex)", text: $mfpAddr)
                    HexField(title: "Key (16 bytes)", text: $mfpKeyHex)
                    PrimaryActionButton(title: "Write Perso", systemImage: "key", tint: Phreak.amber) {
                        model.run {
                            guard let num = Client.mfplusKeyNumber(mfpAddr), let key = model.bytes(mfpKeyHex, 16) else {
                                model.error = "Bad key address or key"; return
                            }
                            let sw = try await model.client.mfplusWritePerso(keyNumber: num, key16: key)
                            output = "WritePerso: SW 0x\(String(sw, radix: 16))"
                        }
                    }
                    PrimaryActionButton(title: "Commit (SL0 -> SL3)", systemImage: "checkmark.seal", tint: Phreak.red) {
                        model.run {
                            let sw = try await model.client.mfplusCommitPerso()
                            output = "CommitPerso: SW 0x\(String(sw, radix: 16))"
                        }
                    }
                }
            }
            Section("Reader: MIFARE magic auth") {
                Text("Raw auth with a magic (backdoor) card's own command byte instead of the normal "
                     + "0x60/0x61 MIFARE auth -- e.g. 0x80 for Gen1a/GDM.")
                    .font(.footnote).foregroundStyle(.secondary)
                HexField(title: "Auth type (1 byte hex, e.g. 80)", text: $maTypeHex)
                TextField("Block", text: $maBlock).keyboardType(.numberPad)
                HexField(title: "Key (6 bytes)", text: $maKeyHex)
                PrimaryActionButton(title: "Magic Auth", systemImage: "key.fill", tint: Phreak.cyan) {
                    model.run {
                        guard let type = model.bytes(maTypeHex, 1)?.first, let block = UInt8(maBlock),
                              let key = model.bytes(maKeyHex, 6) else { model.error = "Bad input"; return }
                        try await model.client.mf1MagicAuth(type: type, block: block, key6: key)
                        output = "Magic auth OK"
                    }
                }
            }
            Section("Passive sniff gate test") {
                Text("Listen-only with our own field off: waits for one card->reader frame under an "
                     + "external reader's field. For checking the uplink sniff gate, not full sniffing.")
                    .font(.footnote).foregroundStyle(.secondary)
                TextField("Timeout (ms)", text: $passiveTimeoutMs).keyboardType(.numberPad)
                PrimaryActionButton(title: "Listen", systemImage: "ear", tint: Phreak.cyan) {
                    model.run {
                        let ms = UInt16(passiveTimeoutMs) ?? 2000
                        if let r = try await model.client.hf14aPassiveRecv(timeoutMs: ms) {
                            output = "err 0x\(String(r.errReg, radix: 16)), \(r.bits) bits\n\(r.data.hex)"
                        } else {
                            output = "Nothing heard in \(ms)ms"
                        }
                    }
                }
            }
            Section("DESFire") {
                PrimaryActionButton(title: "Get Info", systemImage: "info.circle", tint: Phreak.cyan) {
                    model.run {
                        let i = try await model.client.desfireGetInfo()
                        output = "UID \(i.uid.hex)\napps \(i.numApps) files \(i.numFiles)\npool \(i.poolUsed)/\(i.poolSize)"
                    }
                }
                PrimaryActionButton(title: "Reader: Get Version (real card)", systemImage: "antenna.radiowaves.left.and.right", tint: Phreak.cyan) {
                    model.run { output = try await model.client.desfireReaderGetVersion().hex }
                }
                PrimaryActionButton(title: "Get Stats", systemImage: "chart.bar", tint: Phreak.cyan) {
                    model.run {
                        let s = try await model.client.desfireGetStats()
                        output = "rx \(s.framesRx) tx \(s.framesTx) errs \(s.engineErrors)"
                    }
                }
                PrimaryActionButton(title: "Factory Blank Emulated Card", systemImage: "trash", tint: Phreak.red) {
                    model.run { output = "Factory blank: " + (try await model.client.desfireFactoryBlank()).hex }
                }
            }
            Section("DESFire — Reader-Mode Scan (real card)") {
                Text("GetVersion + application-ID enumeration over the generic reader APDU "
                     + "command — read-only, no key needed.")
                    .font(.footnote).foregroundStyle(.secondary)
                PrimaryActionButton(title: "Scan: Version + AIDs", systemImage: "antenna.radiowaves.left.and.right", tint: Phreak.cyan) {
                    model.run {
                        let v = try await model.client.desfireGetVersion()
                        let aids = try await model.client.desfireGetAppIds()
                        var lines = [
                            "HW: \(v.vendorName) \(v.typeName) \(v.generationName), storage \(v.storageName), \(v.protocolName)",
                        ]
                        if let uid = v.uid { lines.append("UID: \(uid.hex)") }
                        if let batch = v.batch { lines.append("Batch: \(batch.hex)") }
                        if let w = v.prodWeek, let y = v.prodYear { lines.append(String(format: "Production: week %02d / 20%02d", Int(w), Int(y))) }
                        lines.append(aids.isEmpty ? "AIDs: none (PICC master only)" : "AIDs: " + aids.map(\.hex).joined(separator: ", "))
                        output = lines.joined(separator: "\n")
                    }
                }
            }
            Section("DESFire — Reader-Mode Auth (real card on reader)") {
                Text("Authenticates against a real card's key diversification response, ISO7816-4 "
                     + "wrapped, in one firmware call (no per-frame USB round trips).")
                    .font(.footnote).foregroundStyle(.secondary)
                HexField(title: "Key number (1 byte hex)", text: $desKeyNoHex)
                Picker("Algorithm", selection: $desAlgorithm) {
                    ForEach(DesfireAuthAlgorithm.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                HexField(title: "Key (16 bytes AES/2TDEA, 24 bytes 3TDEA)", text: $desKeyHex)
                HexField(title: "AID (3 bytes hex, blank = PICC level)", text: $desAidHex)
                PrimaryActionButton(title: "Authenticate", systemImage: "lock.open", tint: Phreak.cyan) {
                    model.run {
                        guard let keyNo = model.bytes(desKeyNoHex, 1)?.first else { return }
                        let keyLen = desAlgorithm == .tdea3 ? 24 : 16
                        guard let key = model.bytes(desKeyHex, keyLen) else { return }
                        let aid: Data? = desAidHex.isEmpty ? nil : model.bytes(desAidHex, 3)
                        if !desAidHex.isEmpty && aid == nil { return }
                        let r = try await model.client.desfireReaderAuthIso7816(keyNo: keyNo, algorithm: desAlgorithm, key: key, aid: aid)
                        output = "Auth result: \(r.hex)"
                    }
                }
            }
            Section("DESFire — Emulated Credential Blob") {
                Text("Raw credential blob stored by the emulated DESFire card (set via DATA_CMD_DESFIRE_SET_CREDENTIAL, "
                     + "read back via GET_CREDENTIAL) — not parsed/decoded, since the firmware's own format is opaque "
                     + "from the client side.")
                    .font(.footnote).foregroundStyle(.secondary)
                HexField(title: "Credential blob (hex)", text: $desCredentialHex)
                PrimaryActionButton(title: "Set Credential", systemImage: "square.and.arrow.down", tint: Phreak.cyan) {
                    guard let blob = Data(hex: desCredentialHex) else { model.error = "Invalid hex"; return }
                    desProgress = ""
                    model.run {
                        try await model.client.desfireSetCredential(blob) { sent, total in
                            Task { @MainActor in desProgress = "\(sent)/\(total) bytes" }
                        }
                        output = "Credential set (\(blob.count) bytes)"
                    }
                }
                PrimaryActionButton(title: "Get Credential", systemImage: "square.and.arrow.up", tint: Phreak.cyan) {
                    desProgress = ""
                    model.run {
                        let blob = try await model.client.desfireGetCredential { recv, total in
                            Task { @MainActor in desProgress = "\(recv)/\(total) bytes" }
                        }
                        desCredentialHex = blob.hex
                        output = "Credential read (\(blob.count) bytes)"
                    }
                }
                if !desProgress.isEmpty { Text(desProgress).font(.footnote).foregroundStyle(.secondary) }
            }
            if !output.isEmpty { OutputCard(tint: Phreak.cyan, text: output) }
        }
        .navigationTitle("HF Extras (14B/DESFire)")
        .phreakBackground()
    }
}
