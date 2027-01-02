import ChameleonKit
import SwiftUI

struct LFView: View {
    @EnvironmentObject var model: AppModel
    @State private var result = ""
    @State private var searching = false
    @State private var adcResult = ""
    @State private var lfSamples: [UInt8] = []
    @State private var sniffResult = ""
    private let gridColumns = [GridItem(.flexible()), GridItem(.flexible())]
    private enum LFPage { case proto(LFProtocol), t55, hitag2, em4x05 }
    @State private var nav = TileNav<LFPage>()

    var body: some View {
        List {
            PhreakHeader(subtitle: "low frequency", tint: Phreak.amber)
            searchHero
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            // A flat list of 12 near-identical amber rows here read as a wall
            // of list rows, out of step with Device's Tools grid. Same
            // destinations, grid layout.
            Section {
                LazyVGrid(columns: gridColumns, spacing: 12) {
                    ForEach(LFProtocol.all) { p in
                        NavGridTile(title: p.name, systemImage: "waveform.path", tint: Phreak.amber, route: .proto(p), nav: $nav)
                    }
                }
                .padding(.vertical, 4)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } header: { SectionLabel("Read & Clone", "doc.on.doc", Phreak.amber) }
            Section {
                LazyVGrid(columns: gridColumns, spacing: 12) {
                    NavGridTile(title: "T55xx", systemImage: "square.3.layers.3d", tint: Phreak.violet, route: .t55, nav: $nav)
                    NavGridTile(title: "Hitag2", systemImage: "lock.rectangle", tint: Phreak.violet, route: .hitag2, nav: $nav)
                    NavGridTile(title: "EM4x05 / 4x69", systemImage: "cpu", tint: Phreak.violet, route: .em4x05, nav: $nav)
                }
                .padding(.vertical, 4)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } header: { SectionLabel("Chips", "memorychip", Phreak.violet) }
            Section {
                PrimaryActionButton(title: "Start Sniff", systemImage: "waveform", tint: Phreak.amber) {
                    model.run {
                        let d = try await model.client.lfSniff(timeoutMs: 2000)
                        sniffResult = d.hex
                        lfSamples = [UInt8](d)
                    }
                }
                if !sniffResult.isEmpty { OutputCard(tint: Phreak.amber, text: sniffResult) }
                if !lfSamples.isEmpty { LfWaveformSection(samples: lfSamples) }
            } header: {
                SectionLabel("LF Sniff", "waveform.path.ecg", Phreak.amber)
            } footer: {
                Text("Captures the raw amplitude on the LF coil for 2s -- for an unknown or undecoded card, not a specific protocol read.")
            }
            Section {
                PrimaryActionButton(title: "ADC Raw Read", systemImage: "waveform", tint: Phreak.violet) {
                    model.run {
                        let d = try await model.client.adcGenericRead()
                        adcResult = d.hex
                    }
                }
                if !adcResult.isEmpty { OutputCard(text: adcResult) }
            } header: {
                SectionLabel("Diagnostics", "stethoscope", Phreak.violet)
            } footer: {
                Text("Raw ADC samples from the LF coil with the field on -- for eyeballing an unknown signal, not a decoded protocol.")
            }
        }
        .navigationTitle("LF")
        .phreakBackground()
        .tileDestination($nav) { page in
            switch page {
            case .proto(let p): LFProtocolView(proto: p)
            case .t55: T55View()
            case .hitag2: Hitag2View()
            case .em4x05: EM4x05View()
            }
        }
    }

    private var searchHero: some View {
        CardSurface {
            VStack(spacing: 14) {
                Image(systemName: "antenna.radiowaves.left.and.right.circle")
                    .font(.system(size: 34))
                    .foregroundStyle(Phreak.amber)
                Text(searching ? "Searching…" : "Ready to Search")
                    .font(.title3.weight(.bold))
                Text("Place a card on the device to search all LF protocols")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                PrimaryActionButton(title: "Search All Protocols", systemImage: "magnifyingglass", tint: Phreak.amber, disabled: searching) {
                    searching = true
                    result = ""
                    model.run {
                        defer { searching = false }
                        let r = try await model.client.searchLF()
                        let p = LFProtocol.of(r.type)
                        result = "\(TagType.name(r.type))  \(p?.format(r.id) ?? r.id.hex)"
                    }
                }
                if !result.isEmpty { Mono(result) }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }
}

struct LFProtocolView: View {
    @EnvironmentObject var model: AppModel
    let proto: LFProtocol
    @State private var id = ""
    @State private var status = ""
    @State private var confirm = false
    // HID and ioProx builders
    @State private var format = "1"
    @State private var version = "1"
    @State private var fc = ""
    @State private var cn = ""

    var body: some View {
        Form {
            if proto.scan != nil {
                Section {
                    PrimaryActionButton(title: "Read Card", systemImage: "antenna.radiowaves.left.and.right", tint: Phreak.amber) {
                        act("Read") { id = proto.format(try await model.client.scanLF(proto)) }
                    }
                }
            }
            Section(proto.isText ? "ID (\(proto.length) characters)" : "ID (\(proto.variant(for: id).length) bytes hex)") {
                HexField(title: "ID", text: $id)
                if proto.id == 200, let d = proto.parse(id), let h = HIDProx(d) {
                    Text("Format \(h.format)  FC \(h.fc)  CN \(h.cn)")
                }
                if proto.id == 201, !id.isEmpty {
                    PrimaryActionButton(title: "Decode Raw", systemImage: "wand.and.stars", tint: Phreak.amber) {
                        act("Decoded") {
                            guard let raw = proto.parse(id) else { model.error = "Need \(proto.length) bytes of hex"; return }
                            // The scanned ID is the 16-byte emu/clone payload; the
                            // firmware's decoder wants only the 8 raw card bytes
                            // (offset 4, same layout ioProxCard() itself returns).
                            let raw8 = raw.count >= 12 ? raw.subdata(in: (raw.startIndex + 4)..<(raw.startIndex + 12)) : raw
                            let card = try await model.client.ioProxDecodeRaw(raw8)
                            status = "ver \(card.version)  fc \(card.fc)  cn \(card.cn)"
                        }
                    }
                }
            }
            if proto.id == 200 || proto.id == 201 { builder }
            Section {
                if proto.write != nil {
                    PrimaryActionButton(title: "Clone to T55xx", systemImage: "doc.on.doc", tint: Phreak.amber, disabled: proto.variant(for: id).parse(id) == nil) {
                        confirm = true
                    }
                }
                if !status.isEmpty { Text(status) }
            }
        }
        .navigationTitle(proto.name)
        .phreakBackground()
        .confirmationDialog("Overwrite the card on the antenna?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Write", role: .destructive) {
                let p = proto.variant(for: id)
                guard let d = p.parse(id) else { return }
                act("Written") { try await model.client.clone(p, d) }
            }
        }
    }

    private var builder: some View {
        Section("Build from numbers") {
            if proto.id == 200 {
                TextField("Format", text: $format).keyboardType(.numberPad)
            } else {
                TextField("Version", text: $version).keyboardType(.numberPad)
            }
            TextField("Facility code", text: $fc).keyboardType(.numberPad)
            TextField("Card number", text: $cn).keyboardType(.numberPad)
            PrimaryActionButton(title: "Build ID", systemImage: "hammer", tint: Phreak.amber) {
                if proto.id == 200, let f = UInt8(format), let a = UInt32(fc), let b = UInt64(cn) {
                    id = HIDProx(format: f, fc: a, cn: b).payload.hex
                } else if proto.id == 201, let v = UInt8(version), let a = UInt8(fc), let b = UInt16(cn) {
                    act("Built") { id = try await model.client.composeIoProx(version: v, fc: a, cn: b).hex }
                } else {
                    model.error = "Number out of range"
                }
            }
        }
    }

    private func act(_ done: String, _ op: @escaping @MainActor () async throws -> Void) {
        status = "Working"
        model.run {
            do {
                try await op()
                status = done
            } catch {
                status = ""
                throw error
            }
        }
    }
}

struct T55View: View {
    @EnvironmentObject var model: AppModel
    @State private var block = 0
    @State private var rf: UInt8 = 32
    @State private var page1 = false
    @State private var biphase = false
    @State private var password = ""
    @State private var word = ""
    @State private var q5 = false
    @State private var out = ""
    @State private var pending: (() -> Void)?
    @State private var dumping = false
    @State private var dumpLines: [String] = []
    @State private var dumpStatus = ""

    var body: some View {
        Form {
            Section("Address") {
                Stepper("Block \(block)", value: $block, in: 0...(page1 ? 3 : 7))
                Toggle("Page 1", isOn: $page1)
                    .onChange(of: page1) { on in if on { block = min(block, 3) } }
                HexField(title: "Password (4 bytes, optional)", text: $password)
            }
            Section("Read") {
                Picker("Bit rate", selection: $rf) {
                    ForEach([8, 16, 32, 40, 50, 64, 100, 128] as [UInt8], id: \.self) { Text("RF/\($0)").tag($0) }
                }
                Toggle("Biphase", isOn: $biphase)
                PrimaryActionButton(title: "Read Block", systemImage: "doc.text.magnifyingglass", tint: Phreak.amber) {
                    guard let p = pwd() else { return }
                    out = ""
                    model.run {
                        out = try await model.client.t55Read(block: UInt8(block), rfN: rf, password: p.value,
                                                             page1: page1, biphase: biphase)
                    }
                }
            }
            if !out.isEmpty { OutputCard(tint: Phreak.amber, text: out) }
            Section {
                PrimaryActionButton(title: dumping ? "Dumping…" : "Dump All Blocks", systemImage: "square.stack.3d.down.forward",
                                     tint: Phreak.amber, disabled: dumping) {
                    guard let p = pwd() else { return }
                    dumping = true
                    dumpLines = []
                    model.run {
                        defer { dumping = false }
                        try await dumpAll(password: p.value)
                    }
                }
                if !dumpLines.isEmpty { OutputLinesCard(tint: Phreak.amber, lines: dumpLines) }
                if !dumpStatus.isEmpty { Text(dumpStatus).font(.footnote).foregroundStyle(.secondary) }
            } header: {
                Text("Dump")
            } footer: {
                // Unlike a MIFARE Classic block, a T55xx block has no fixed
                // decode -- the current bit rate/biphase setting above is used
                // for every block, same as reading each one by hand. Saved as
                // raw demodulated bits, not decoded words.
                Text("Reads blocks 0-\(page1 ? 3 : 7) with the current bit rate/biphase above and saves the raw bits to a file.")
            }
            Section("Write") {
                HexField(title: "Data (4 bytes)", text: $word)
                PrimaryActionButton(title: "Write Block", systemImage: "square.and.arrow.down", tint: Phreak.amber) {
                    guard let p = pwd(), let w = model.bytes(word, 4) else { return }
                    let value = w.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                    pending = { run { try await model.client.t55Write(block: UInt8(block), word: value,
                                                                      password: p.value, page1: page1) } }
                }
            }
            Section("Wipe") {
                Toggle("Q5/T5555", isOn: $q5)
                PrimaryActionButton(title: "Wipe Tag", systemImage: "trash", tint: Phreak.red) {
                    guard let p = pwd() else { return }
                    pending = { run { try await model.client.t55Wipe(password: p.value, q5: q5) } }
                }
            }
        }
        .navigationTitle("T55xx")
        .phreakBackground()
        .confirmationDialog("Write to the card on the antenna?",
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible) {
            Button("Write", role: .destructive) { pending?() }
        }
    }

    private func dumpAll(password: UInt32?) async throws {
        let count = page1 ? 4 : 8
        var lines: [String] = []
        for b in 0..<count {
            let bits = (try? await model.client.t55Read(block: UInt8(b), rfN: rf, password: password,
                                                         page1: page1, biphase: biphase)) ?? "read failed"
            lines.append("Block \(b): \(bits)")
            dumpLines = lines
            dumpStatus = "Block \(b + 1) of \(count)"
        }
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let name = "lf-t55-page\(page1 ? 1 : 0)-rf\(rf)\(biphase ? "-biphase" : "").txt"
        var url = dir.appendingPathComponent(name)
        var n = 1
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("lf-t55-page\(page1 ? 1 : 0)-rf\(rf)\(biphase ? "-biphase" : "")-\(n).txt")
            n += 1
        }
        let text = lines.joined(separator: "\n") + "\n"
        dumpStatus = (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil
            ? "Saved \(url.lastPathComponent)" : "Save failed"
    }

    // nil on bad input; value is nil when the field is empty
    private func pwd() -> (value: UInt32?, ok: Bool)? {
        if password.isEmpty { return (nil, true) }
        guard let d = model.bytes(password, 4) else { return nil }
        return (d.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }, true)
    }

    private func run(_ op: @escaping @MainActor () async throws -> Void) {
        out = "Writing"
        model.run {
            do {
                try await op()
                out = "Done"
            } catch {
                out = ""
                throw error
            }
        }
    }
}

struct Hitag2View: View {
    @EnvironmentObject var model: AppModel
    @State private var password = "4D494B52"
    @State private var key = "4F4E4D494B52"
    @State private var nrar = ""
    @State private var count = 8
    @State private var both = false
    @State private var lines: [String] = []
    @State private var emu = ""

    var body: some View {
        Form {
            Section("Read tag") {
                HexField(title: "Password (4 bytes)", text: $password)
                PrimaryActionButton(title: "Read with Password", systemImage: "key", tint: Phreak.amber) { read(.hitag2Read, password, 4) }
                HexField(title: "Crypto key (6 bytes)", text: $key)
                PrimaryActionButton(title: "Read with Key", systemImage: "key.fill", tint: Phreak.amber) { read(.hitag2CryptoRead, key, 6) }
                HexField(title: "nR aR (8 bytes)", text: $nrar)
                PrimaryActionButton(title: "Replay nR aR", systemImage: "arrow.counterclockwise", tint: Phreak.amber) { read(.hitag2Crack, nrar, 8) }
            }
            Section("Nonces") {
                Stepper("Count \(count)", value: $count, in: 1...255)
                PrimaryActionButton(title: "Generate", systemImage: "number", tint: Phreak.amber) {
                    guard let k = model.bytes(key, 6) else { return }
                    show { ["Generated \(try await model.client.hitag2GenNonces(key: k, count: UInt8(count)))"] }
                }
                PrimaryActionButton(title: "Show Collected", systemImage: "list.bullet", tint: Phreak.amber) {
                    show { try await model.client.hitag2Nonces().map(\.hex) }
                }
                PrimaryActionButton(title: "Clear", systemImage: "trash", tint: Phreak.red) {
                    show {
                        try await model.client.clearHitag2Nonces()
                        return ["Cleared"]
                    }
                }
            }
            Section("Emulation (active slot, 32 bytes)") {
                HexField(title: "Pages 0-7", text: $emu)
                PrimaryActionButton(title: "Get", systemImage: "arrow.down.doc", tint: Phreak.amber) {
                    model.run { emu = try await model.client.hitag2Emu().map(\.hex).joined() }
                }
                PrimaryActionButton(title: "Set", systemImage: "arrow.up.doc", tint: Phreak.amber) {
                    guard let d = model.bytes(emu, 32) else { return }
                    show {
                        try await model.client.setHitag2Emu(d)
                        return ["Saved"]
                    }
                }
            }
            Section("Diagnostic") {
                Toggle("Both edges", isOn: $both)
                PrimaryActionButton(title: "Raw Capture", systemImage: "waveform", tint: Phreak.amber) {
                    show { [try await model.client.hitag2RawCapture(bothEdges: both).map(String.init).joined(separator: " ")] }
                }
            }
            if !lines.isEmpty { OutputLinesCard(tint: Phreak.amber, lines: lines) }
        }
        .navigationTitle("Hitag2")
        .phreakBackground()
    }

    private func read(_ cmd: Cmd, _ text: String, _ n: Int) {
        guard let k = model.bytes(text, n) else { return }
        show {
            try await model.client.hitag2Read(cmd, k).enumerated().map { "Page \($0.offset)  \($0.element.hex)" }
        }
    }

    private func show(_ op: @escaping @MainActor () async throws -> [String]) {
        lines = []
        model.run { lines = try await op() }
    }
}

struct EM4x05View: View {
    @EnvironmentObject var model: AppModel
    @State private var password = "00000000"
    @State private var tag: EM4x05?

    var body: some View {
        Form {
            HexField(title: "Password (4 bytes)", text: $password)
            PrimaryActionButton(title: "Read", systemImage: "doc.text.magnifyingglass", tint: Phreak.amber) {
                guard let d = model.bytes(password, 4) else { return }
                tag = nil
                model.run {
                    tag = try await model.client.em4x05(password: d.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
                }
            }
            if let t = tag {
                LabeledContent("Chip", value: t.is4x69 ? "EM4x69" : "EM4x05")
                LabeledContent("Config", value: String(format: "%08X", t.config))
                LabeledContent("UID", value: String(format: "%08X", t.uid))
                if t.is4x69 { LabeledContent("UID high", value: String(format: "%08X", t.uidHi)) }
            }
        }
        .navigationTitle("EM4x05")
        .phreakBackground()
    }
}
