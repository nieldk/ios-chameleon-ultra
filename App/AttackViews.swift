import SwiftUI
import ChameleonKit

// MARK: - MIFARE Classic reader attacks (MfcDump / check-keys / darkside)

struct HfAttacksView: View {
    @EnvironmentObject var model: AppModel
    @State private var blockHex = "04"
    @State private var keyHex = "FFFFFFFFFF"
    @State private var keyType: MfcKeyType = .a
    @State private var output = ""
    @State private var prng: String?
    @State private var dump: [String] = []

    var body: some View {
        Form {
            Section("Target block") {
                HexField(title: "Block (1 byte hex)", text: $blockHex)
                Picker("Key type", selection: $keyType) {
                    Text("A").tag(MfcKeyType.a); Text("B").tag(MfcKeyType.b)
                }.pickerStyle(.segmented)
                HexField(title: "Key (6 bytes hex)", text: $keyHex)
            }
            Section("PRNG / support") {
                PrimaryActionButton(title: "Detect PRNG", systemImage: "waveform.badge.magnifyingglass", tint: Phreak.cyan) {
                    model.run {
                        let p = try await self.model.client.mf1DetectPrng()
                        self.prng = Self.prngText(p)
                    }
                }
                if let prng { Text(prng).font(.footnote).foregroundStyle(.secondary) }
            }
            Section("Single block") {
                PrimaryActionButton(title: "Read Block", systemImage: "doc.text.magnifyingglass", tint: Phreak.cyan) {
                    model.run {
                        guard let b = model.bytes(blockHex, 1), let k = model.bytes(keyHex, 6) else { return }
                        let d = try await model.client.mf1ReadOneBlock(block: b[0], type: keyType, key: k)
                        output = d.hex
                    }
                }
                PrimaryActionButton(title: "Check Key on Block", systemImage: "key.fill", tint: Phreak.cyan) {
                    model.run {
                        guard let b = model.bytes(blockHex, 1), let k = model.bytes(keyHex, 6) else { return }
                        let found = try await model.client.mf1CheckKeysOnBlock(block: b[0], type: keyType, keys: [k])
                        output = found.map { "found: \($0.hex)" } ?? "not found"
                    }
                }
            }
            Section("Darkside (static/weak PRNG only)") {
                PrimaryActionButton(title: "Run Darkside Acquire", systemImage: "bolt.shield", tint: Phreak.red) {
                    model.run {
                        guard let b = model.bytes(blockHex, 1) else { return }
                        let (status, r) = try await model.client.mf1DarksideAcquire(block: b[0], type: keyType, firstRecover: true, syncMax: 30)
                        output = r.map { "uid=\(String($0.uid, radix: 16)) nt1=\(String($0.nt1, radix: 16))" } ?? "status: \(status)"
                    }
                }
            }
            if !output.isEmpty { OutputCard(tint: Phreak.cyan, text: output) }
            Section("Quick dump (blocks 0–3 with current key)") {
                PrimaryActionButton(title: "Dump Sector 0", systemImage: "square.stack.3d.down.forward", tint: Phreak.cyan) {
                    model.run {
                        guard let k = model.bytes(keyHex, 6) else { return }
                        var rows: [String] = []
                        for b in 0...3 {
                            if let d = try? await model.client.mf1ReadOneBlock(block: UInt8(b), type: keyType, key: k) {
                                rows.append("[\(b)] \(d.hex)")
                            } else {
                                rows.append("[\(b)] — auth failed —")
                            }
                        }
                        dump = rows
                    }
                }
            }
            if !dump.isEmpty { OutputLinesCard(title: "Sector 0 Dump", tint: Phreak.cyan, lines: dump) }
        }
        .navigationTitle("MFC Attacks")
        .phreakBackground()
    }

    static func prngText(_ p: UInt8) -> String {
        switch p {
        case 0: return "static (darkside works)"
        case 1: return "weak (hardnested works)"
        case 2: return "hard / random (nested only, with a known key)"
        default: return "unknown (\(p))"
        }
    }
}

// MARK: - Raw 14A / sniffing

struct Hf14ARawView: View {
    @EnvironmentObject var model: AppModel
    @State private var dataHex = "3000"
    @State private var bitlenText = ""
    @State private var opts = Client.Raw14AOptions()
    @State private var output = ""
    @State private var lfSamples: [UInt8] = []

    var body: some View {
        Form {
            Section("Frame") {
                HexField(title: "Data (hex)", text: $dataHex)
                TextField("Bit length (blank = byte count × 8)", text: $bitlenText)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
            }
            Section("Flags") {
                Toggle("Activate RF field", isOn: $opts.activateField)
                Toggle("Wait for response", isOn: $opts.waitResponse)
                Toggle("Append CRC", isOn: $opts.appendCrc)
                Toggle("Auto-select tag", isOn: $opts.autoSelect)
                Toggle("Keep RF field on", isOn: $opts.keepField)
                Toggle("Check response CRC", isOn: $opts.checkResponseCrc)
            }
            Section {
                PrimaryActionButton(title: "Send Raw Frame", systemImage: "paperplane.fill", tint: Phreak.cyan) {
                    model.run {
                        guard let d = Data(hex: dataHex) else { model.error = "Bad hex"; return }
                        let bits = Int(bitlenText)
                        output = try await model.client.hf14aRaw(opts, data: d, bitlen: bits).hex
                    }
                }
            }
            Section("Sniffing") {
                PrimaryActionButton(title: "Sniff HF14A for 5s", systemImage: "waveform", tint: Phreak.cyan) {
                    model.run { output = try await model.client.hf14aSniff(timeoutMs: 5000).hex }
                }
                PrimaryActionButton(title: "Sniff LF for 2s", systemImage: "waveform", tint: Phreak.amber) {
                    model.run {
                        let d = try await model.client.lfSniff(timeoutMs: 2000)
                        output = d.hex
                        lfSamples = [UInt8](d)
                    }
                }
            }
            if !lfSamples.isEmpty {
                Section("LF Waveform") { LfWaveformSection(samples: lfSamples) }
            }
            if !output.isEmpty { OutputCard(tint: Phreak.cyan, text: output) }
        }
        .navigationTitle("Raw 14A / Sniff")
        .phreakBackground()
    }
}

// MARK: - HF14A-4 emulated-tag helpers (static response table, EMV capture)

struct Hf14a4View: View {
    @EnvironmentObject var model: AppModel
    @State private var cmdHex = "00A40400"
    @State private var respHex = "9000"
    @State private var info: Client.StaticRespInfo?
    @State private var table: [(cmd: Data, resp: Data)] = []
    @State private var emvOutput = ""
    @State private var capturedApdu: Data?
    @State private var liveRespHex = "9000"
    @State private var liveStatus = ""

    var body: some View {
        Form {
            Section("Static command/response pairs") {
                HexField(title: "APDU/command (hex)", text: $cmdHex)
                HexField(title: "Response (hex)", text: $respHex)
                PrimaryActionButton(title: "Add Pair", systemImage: "plus.circle", tint: Phreak.cyan) {
                    model.run {
                        guard let c = Data(hex: cmdHex), let r = Data(hex: respHex) else { model.error = "Bad hex"; return }
                        try await model.client.hf14a4AddStaticResponse(cmd: c, resp: r)
                        try await refresh()
                    }
                }
                PrimaryActionButton(title: "Clear All", systemImage: "trash", tint: Phreak.red) {
                    model.run { try await model.client.hf14a4ClearStaticResponses(); try await refresh() }
                }
            }
            if let info {
                Section("Storage") {
                    Text("Flash: \(info.flashCount) pairs, \(info.flashBytes) bytes")
                    Text("RAM: \(info.ramCount) pairs, \(info.ramBytes) bytes")
                }
            }
            Section("Table") {
                PrimaryActionButton(title: "Refresh", systemImage: "arrow.clockwise", tint: Phreak.cyan) { model.run { try await refresh() } }
            }
            if !table.isEmpty {
                OutputLinesCard(title: "Static Response Table", tint: Phreak.cyan,
                                lines: table.map { "\($0.cmd.hex) → \($0.resp.hex)" })
            }
            Section("Live Capture (answer a real reader by hand)") {
                PrimaryActionButton(title: "Poll for Pending APDU", systemImage: "antenna.radiowaves.left.and.right", tint: Phreak.cyan) {
                    model.run {
                        capturedApdu = try await model.client.hf14a4ApduRecv()
                        liveStatus = capturedApdu == nil ? "No reader waiting right now -- poll again" : "Reader is waiting on a response"
                    }
                }
                if let apdu = capturedApdu {
                    Text("Captured: \(apdu.hex)").font(.system(.footnote, design: .monospaced))
                    HexField(title: "Response (hex)", text: $liveRespHex)
                    PrimaryActionButton(title: "Send Response", systemImage: "paperplane", tint: Phreak.cyan) {
                        model.run {
                            guard let r = Data(hex: liveRespHex) else { model.error = "Bad hex"; return }
                            try await model.client.hf14a4ApduSend(r)
                            liveStatus = "Sent -- reader's WTX hold released"
                        }
                    }
                    PrimaryActionButton(title: "Send + Save as Static Pair", systemImage: "square.and.arrow.down", tint: Phreak.cyan) {
                        model.run {
                            guard let r = Data(hex: liveRespHex) else { model.error = "Bad hex"; return }
                            try await model.client.hf14a4ApduSend(r)
                            try await model.client.hf14a4AddStaticResponse(cmd: apdu, resp: r)
                            try await refresh()
                            liveStatus = "Sent and saved as a static pair"
                        }
                    }
                }
                if !liveStatus.isEmpty { Text(liveStatus).font(.footnote).foregroundStyle(.secondary) }
            }
            Section("EMV static capture (read a real card once)") {
                PrimaryActionButton(title: "Scan EMV Card", systemImage: "creditcard", tint: Phreak.cyan) {
                    model.run { emvOutput = try await model.client.hf14a4EmvScan().hex }
                }
            }
            if !emvOutput.isEmpty { OutputCard(title: "EMV Output", tint: Phreak.cyan, text: emvOutput) }
        }
        .navigationTitle("Static Response / Live APDU (HF14A-4)")
        .phreakBackground()
        .task { try? await refresh() }
    }

    func refresh() async throws {
        info = try await model.client.hf14a4StaticRespInfo()
        table = try await model.client.hf14a4DumpStaticResponses()
    }
}
