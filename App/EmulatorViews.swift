import ChameleonKit
import SwiftUI

// everything here acts on the active slot
struct EmulatorView: View {
    @EnvironmentObject var model: AppModel
    private let columns = [GridItem(.flexible()), GridItem(.flexible())]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PhreakHeader(subtitle: "active-slot emulation", tint: Phreak.violet)
                if let s = model.slots.first(where: { $0.id == model.active }) {
                    CardSurface {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Active Slot \(s.id + 1)").font(.title3.weight(.bold))
                            HStack { Text("HF").foregroundStyle(.secondary); Spacer(); Mono(TagType.name(s.hfType)) }.font(.subheadline)
                            HStack { Text("LF").foregroundStyle(.secondary); Spacer(); Mono(TagType.name(s.lfType)) }.font(.subheadline)
                        }
                    }
                    Text("Edit").font(.headline).foregroundStyle(.secondary)
                    LazyVGrid(columns: columns, spacing: 14) {
                        if let p = LFProtocol.of(s.lfType), p.set != nil {
                            NavigationLink { LFEmuView(proto: p) } label: {
                                GridTileLabel(title: "LF ID", systemImage: "antenna.radiowaves.left.and.right", tint: Phreak.amber)
                            }
                        }
                        if s.lfType == 400 {
                            NavigationLink { Hitag2View() } label: {
                                GridTileLabel(title: "Hitag2 Pages", systemImage: "lock.rectangle", tint: Phreak.amber)
                            }
                        }
                        if s.hfType >= 1000 && s.hfType < 4000 {
                            NavigationLink { AntiCollView() } label: {
                                GridTileLabel(title: "UID / ATQA / SAK", systemImage: "number", tint: Phreak.cyan)
                            }
                        }
                        if mf1Blocks(s.hfType) > 0 {
                            NavigationLink { MF1View(blocks: mf1Blocks(s.hfType)) } label: {
                                GridTileLabel(title: "MIFARE Classic", systemImage: "square.stack.3d.up.fill", tint: Phreak.cyan)
                            }
                        }
                        if (1100...1108).contains(s.hfType) {
                            NavigationLink { MFUView() } label: {
                                GridTileLabel(title: "Ultralight / NTAG", systemImage: "tag.fill", tint: Phreak.cyan)
                            }
                        }
                    }
                } else {
                    CardSurface { Text("No active slot data yet").foregroundStyle(.secondary) }
                }
            }
            .padding(16)
        }
        .navigationTitle("Emulator")
        .background(Phreak.bg)
        .refreshable { model.run { try await model.refresh() } }
    }
}

struct LFEmuView: View {
    @EnvironmentObject var model: AppModel
    let proto: LFProtocol
    @State private var id = ""
    @State private var status = ""

    var body: some View {
        Form {
            HexField(title: "ID", text: $id)
            PrimaryActionButton(title: "Write to Slot", systemImage: "square.and.arrow.down", tint: Phreak.violet) {
                guard let d = proto.parse(id) else {
                    model.error = "Need \(proto.length) \(proto.isText ? "characters" : "bytes of hex")"
                    return
                }
                model.run {
                    try await model.client.setEmuID(proto, d)
                    status = "Saved"
                }
            }
            if !status.isEmpty { Text(status) }
        }
        .navigationTitle(proto.name)
        .phreakBackground()
        .task { model.run { id = proto.format(try await model.client.emuID(proto)) } }
    }
}

struct AntiCollView: View {
    @EnvironmentObject var model: AppModel
    @State private var uid = ""
    @State private var atqa = ""
    @State private var sak = ""
    @State private var ats = ""
    @State private var status = ""

    var body: some View {
        Form {
            Section("UID (4, 7 or 10 bytes)") { HexField(title: "UID", text: $uid) }
            Section("ATQA (as sent)") { HexField(title: "ATQA", text: $atqa) }
            Section("SAK") { HexField(title: "SAK", text: $sak) }
            Section("ATS") { HexField(title: "ATS", text: $ats) }
            PrimaryActionButton(title: "Save", systemImage: "checkmark.circle", tint: Phreak.cyan) {
                var a = AntiColl()
                guard let u = Data(hex: uid), let q = Data(hex: atqa), let t = Data(hex: ats),
                      let s = model.bytes(sak, 1) else { return }
                (a.uid, a.atqa, a.ats, a.sak) = (u, q, t, s[s.startIndex])
                model.run {
                    try await model.client.setAntiColl(a)
                    status = "Saved"
                }
            }
            if !status.isEmpty { Text(status) }
        }
        .navigationTitle("Anti-collision")
        .phreakBackground()
        .task {
            model.run {
                let a = try await model.client.antiColl()
                (uid, atqa, sak, ats) = (a.uid.hex, a.atqa.hex, String(format: "%02X", a.sak), a.ats.hex)
            }
        }
    }
}

struct MF1View: View {
    @EnvironmentObject var model: AppModel
    let blocks: Int
    @State private var config: MF1Config?
    @State private var data: [Data] = []
    @State private var log: [MF1Auth] = []
    @State private var recoveredKeys: [String] = []

    var body: some View {
        Form {
            if let c = config {
                Section("Settings") {
                    Toggle("Gen1a magic", isOn: bind(\.gen1a, c))
                    Toggle("Gen2 magic", isOn: bind(\.gen2, c))
                    Toggle("Anti-collision from block 0", isOn: bind(\.blockAntiColl, c))
                    Toggle("Reset on field off", isOn: bind(\.fieldOffReset, c))
                    Picker("Write mode", selection: bind(\.writeMode, c)) {
                        ForEach(writeModes.indices, id: \.self) { Text(writeModes[$0]).tag(UInt8($0)) }
                    }
                    Picker("PRNG", selection: bind(\.prng, c)) {
                        Text("Static").tag(UInt8(0))
                        Text("Weak").tag(UInt8(1))
                        Text("Hard").tag(UInt8(2))
                    }
                }
                Section("Detection") {
                    Toggle("Log authentications", isOn: bind(\.detection, c))
                    PrimaryActionButton(title: "Read Log", systemImage: "list.bullet.rectangle", tint: Phreak.cyan) {
                        model.run { log = try await model.client.mf1DetectionLog() }
                    }
                }
                if !log.isEmpty {
                    OutputLinesCard(title: "Detection Log", tint: Phreak.cyan, lines: log.map {
                        "block \($0.block) key \($0.keyB ? "B" : "A")\($0.nested ? " nested" : "")  uid \($0.uid.hex) nt \($0.nt.hex) nr \($0.nr.hex) ar \($0.ar.hex)"
                    })
                    PrimaryActionButton(title: "Recover Keys (mfkey32)", systemImage: "key.viewfinder", tint: Phreak.violet) {
                        recoveredKeys = recoverLogKeys()
                    }
                    if !recoveredKeys.isEmpty {
                        OutputLinesCard(title: "Recovered Keys", tint: Phreak.violet, lines: recoveredKeys)
                    }
                }
            }
            Section("Memory") {
                PrimaryActionButton(title: "Read \(blocks) Blocks", systemImage: "square.stack.3d.down.forward", tint: Phreak.cyan) {
                    model.run { data = try await model.client.mf1Read(count: blocks) }
                }
                ForEach(Array(data.enumerated()), id: \.offset) { i, d in
                    BlockRow(label: "Block \(i)", value: d, length: 16) { new in
                        try await model.client.mf1Write(block: i, new)
                        data[i] = new
                    }
                }
            }
        }
        .navigationTitle("MIFARE Classic")
        .phreakBackground()
        .task { model.run { config = try await model.client.mf1Config() } }
    }

    /// A genuine reader authenticating against our emulated card logs its
    /// nr/ar for every auth; two auths against the SAME (uid, block, key
    /// type) give enough keystream to recover the key with mfkey32 (same nt)
    /// or mfkey32v2 (different nt) -- no sniffing of a real card needed,
    /// unlike mfkey64's reader-mode attack.
    private func recoverLogKeys() -> [String] {
        var lines: [String] = []
        var seen = Set<String>()
        let groups = Dictionary(grouping: log) { "\($0.uid.hex)-\($0.block)-\($0.keyB)" }
        for (groupKey, entries) in groups where entries.count >= 2 {
            guard !seen.contains(groupKey) else { continue }
            outer: for i in 0..<entries.count {
                for j in (i + 1)..<entries.count {
                    let a = entries[i], b = entries[j]
                    let key = a.nt == b.nt
                        ? MfcCrypto.key32Recover(uid: a.uid, nt: a.nt, nr0: a.nr, ar0: a.ar, nr1: b.nr, ar1: b.ar)
                        : MfcCrypto.key32v2Recover(uid: a.uid, nt0: a.nt, nr0: a.nr, ar0: a.ar, nt1: b.nt, nr1: b.nr, ar1: b.ar)
                    if let key {
                        lines.append("block \(a.block) key \(a.keyB ? "B" : "A"): \(key.hex)")
                        seen.insert(groupKey)
                        break outer
                    }
                }
            }
        }
        return lines.isEmpty ? ["No key recovered -- need 2 auths with the same uid/block/key type"] : lines
    }

    private func bind<V>(_ key: WritableKeyPath<MF1Config, V>, _ old: MF1Config) -> Binding<V> {
        Binding(get: { old[keyPath: key] }, set: { v in
            var new = old
            new[keyPath: key] = v
            model.run {
                try await model.client.apply(new, over: old)
                config = try await model.client.mf1Config()
            }
        })
    }
}

struct BlockRow: View {
    @EnvironmentObject var model: AppModel
    let label: String
    let value: Data
    let length: Int
    let save: @MainActor (Data) async throws -> Void
    @State private var editing = false
    @State private var text = ""

    var body: some View {
        Button {
            text = value.hex
            editing = true
        } label: {
            VStack(alignment: .leading) {
                Text(label).font(.caption).foregroundStyle(Color.secondary)
                Text(value.hex).font(.footnote.monospaced()).foregroundStyle(Color.primary)
            }
        }
        .alert(label, isPresented: $editing) {
            TextField("Hex", text: $text).autocorrectionDisabled()
            Button("Write") {
                guard let d = model.bytes(text, length) else { return }
                model.run { try await save(d) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

struct MFUView: View {
    @EnvironmentObject var model: AppModel
    @State private var config: MFUConfig?
    @State private var pages: [Data] = []
    @State private var version = ""
    @State private var signature = ""
    @State private var counter = 0
    @State private var value = ""
    @State private var resetTearing = false
    @State private var log: [Data] = []
    @State private var status = ""

    var body: some View {
        Form {
            if let c = config {
                Section("Settings") {
                    Toggle("UID magic", isOn: bind(\.uidMagic, c))
                    Picker("Write mode", selection: bind(\.writeMode, c)) {
                        ForEach(writeModes.indices, id: \.self) { Text(writeModes[$0]).tag(UInt8($0)) }
                    }
                }
                Section("Detection") {
                    Toggle("Log passwords", isOn: bind(\.detection, c))
                    PrimaryActionButton(title: "Read Log", systemImage: "list.bullet.rectangle", tint: Phreak.cyan) {
                        model.run { log = try await model.client.mfuPasswordLog() }
                    }
                }
                if !log.isEmpty { OutputLinesCard(title: "Password Log", tint: Phreak.cyan, lines: log.map(\.hex)) }
            }
            Section("Version and signature") {
                HexField(title: "Version (8 bytes)", text: $version)
                PrimaryActionButton(title: "Save Version", systemImage: "checkmark.circle", tint: Phreak.cyan) {
                    guard let d = model.bytes(version, 8) else { return }
                    done { try await model.client.setMfuVersion(d) }
                }
                HexField(title: "Signature (32 bytes)", text: $signature)
                PrimaryActionButton(title: "Save Signature", systemImage: "checkmark.circle", tint: Phreak.cyan) {
                    guard let d = model.bytes(signature, 32) else { return }
                    done { try await model.client.setMfuSignature(d) }
                }
            }
            Section("Counters") {
                Stepper("Counter \(counter)", value: $counter, in: 0...2)
                TextField("Value", text: $value).keyboardType(.numberPad)
                Toggle("Reset tearing flag", isOn: $resetTearing)
                PrimaryActionButton(title: "Read", systemImage: "doc.text.magnifyingglass", tint: Phreak.cyan) {
                    model.run {
                        let r = try await model.client.mfuCounter(UInt8(counter))
                        value = String(r.value)
                        status = r.tearing ? "Tearing flag set" : "No tearing"
                    }
                }
                PrimaryActionButton(title: "Write", systemImage: "square.and.arrow.down", tint: Phreak.cyan) {
                    guard let v = Int(value), (0...0xFFFFFF).contains(v) else {
                        model.error = "Value must be 0 to 16777215"
                        return
                    }
                    done { try await model.client.setMfuCounter(UInt8(counter), value: v, resetTearing: resetTearing) }
                }
                PrimaryActionButton(title: "Reset Auth Counter", systemImage: "arrow.counterclockwise", tint: Phreak.cyan) {
                    model.run { status = "Old count \(try await model.client.mfuResetAuthCount())" }
                }
                if !status.isEmpty { Text(status) }
            }
            Section("Memory") {
                PrimaryActionButton(title: "Read Pages", systemImage: "square.stack.3d.down.forward", tint: Phreak.cyan) {
                    model.run { pages = try await model.client.mfuPages() }
                }
                ForEach(Array(pages.enumerated()), id: \.offset) { i, d in
                    BlockRow(label: "Page \(i)", value: d, length: 4) { new in
                        try await model.client.mfuWrite(page: i, new)
                        pages[i] = new
                    }
                }
            }
        }
        .navigationTitle("Ultralight / NTAG")
        .phreakBackground()
        .task {
            // not every type has a version or signature
            model.run { config = try await model.client.mfuConfig() }
            version = (try? await model.client.mfuVersion().hex) ?? ""
            signature = (try? await model.client.mfuSignature().hex) ?? ""
        }
    }

    private func done(_ op: @escaping @MainActor () async throws -> Void) {
        model.run {
            try await op()
            status = "Saved"
        }
    }

    private func bind<V>(_ key: WritableKeyPath<MFUConfig, V>, _ old: MFUConfig) -> Binding<V> {
        Binding(get: { old[keyPath: key] }, set: { v in
            var new = old
            new[keyPath: key] = v
            model.run {
                try await model.client.apply(new, over: old)
                config = try await model.client.mfuConfig()
            }
        })
    }
}
