import ChameleonKit
import SwiftUI

// Scan a real MIFARE Classic card, recover its keys from a dictionary, dump it sector by
// sector, and write the dump into a slot's emulator memory, or onto a real blank/magic
// tag — the thing the app couldn't do end-to-end before: every piece (scan, key search,
// block read, block write, gen1a backdoor) existed, but nothing tied them together into
// "store this card" (in a slot, or on another physical tag).
struct CloneMfcView: View {
    @EnvironmentObject var model: AppModel
    @State private var tag: HF14ATag?
    @State private var type: UInt16 = 1001
    @State private var targetSlot = 0
    @State private var nick = ""
    @State private var keysText = mf1DefaultKeys.map { $0.hex }.joined(separator: "\n")
    @State private var found: [Int: (a: Data?, b: Data?)] = [:]
    @State private var dump: [Data] = []
    @State private var incompleteSectors: [Int] = []
    @State private var status = ""
    @State private var busy = false
    @State private var blankMode = 0          // 0 = gen1a, 1 = keyed
    @State private var blankWriteAccess = false

    private var mfcTypes: [UInt16] { TagType.hf.filter { mf1Blocks($0) > 0 } }

    var body: some View {
        Form {
            Section { } header: { SectionLabel("Clone to Slot", "doc.on.doc", Phreak.cyan) }

            Section("1. Scan the physical card") {
                PrimaryActionButton(title: "Scan HF14A", systemImage: "antenna.radiowaves.left.and.right", tint: Phreak.cyan, disabled: busy) {
                    status = "Scanning…"; busy = true
                    model.run {
                        defer { busy = false }
                        let tags = try await model.client.scanHF14A()
                        guard let t = tags.first else { status = "No card found"; return }
                        tag = t
                        type = Self.guessType(sak: t.sak)
                        found = [:]; dump = []; incompleteSectors = []
                        status = "Found UID \(t.uid.hex)  SAK \(String(format: "%02X", t.sak))"
                    }
                }
                if let tag {
                    Mono("UID \(tag.uid.hex)  ATQA \(tag.atqa.hex)  SAK \(String(format: "%02X", tag.sak))")
                    Picker("Card type", selection: $type) {
                        ForEach(mfcTypes, id: \.self) { Text(TagType.name($0)).tag($0) }
                    }
                }
            }

            if tag != nil {
                Section("2. Recover sector keys") {
                    Text("One key per line, hex. The built-in list covers the common defaults.")
                        .font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $keysText).font(.footnote.monospaced()).frame(minHeight: 100)
                    PrimaryActionButton(title: "Find Keys (\(mf1SectorCount(type)) sectors)", systemImage: "key.fill", tint: Phreak.cyan, disabled: busy) {
                        let keys = keysText.split(separator: "\n").compactMap { Data(hex: String($0)) }
                        guard !keys.isEmpty else { model.error = "No valid hex keys"; return }
                        guard keys.count <= 83 else { model.error = "At most 83 keys per search"; return }
                        status = "Searching keys…"; busy = true
                        model.run {
                            defer { busy = false }
                            let hits = try await model.client.mf1CheckKeysOfSectors(
                                mask: mf1SectorMask(mf1SectorCount(type)), keys: keys)
                            var f: [Int: (a: Data?, b: Data?)] = [:]
                            for h in hits {
                                var e = f[h.sector] ?? (nil, nil)
                                if h.type == .a { e.a = h.key } else { e.b = h.key }
                                f[h.sector] = e
                            }
                            found = f
                            status = "\(f.count)/\(mf1SectorCount(type)) sectors keyed"
                        }
                    }
                    if !found.isEmpty {
                        Mono((0..<mf1SectorCount(type)).map { found[$0] != nil ? "✓" : "·" }.joined())
                    }
                }
            }

            if let tag, !found.isEmpty {
                Section("3. Dump the card") {
                    PrimaryActionButton(title: "Read \(mf1Blocks(type)) Blocks", systemImage: "square.stack.3d.down.forward", tint: Phreak.cyan, disabled: busy) {
                        status = "Reading…"; busy = true
                        model.run {
                            defer { busy = false }
                            dump = try await readDump(tag: tag)
                            status = incompleteSectors.isEmpty
                                ? "Dumped \(dump.count) blocks"
                                : "Dumped with \(incompleteSectors.count) sector(s) missing a key: \(incompleteSectors.map { $0 + 1 })"
                        }
                    }
                }
            }

            if let tag, !dump.isEmpty {
                Section("4. Write into a slot") {
                    Picker("Target slot", selection: $targetSlot) {
                        ForEach(model.slots) { s in Text("Slot \(s.id + 1)").tag(s.id) }
                    }
                    TextField("Nickname (optional)", text: $nick)
                    if !incompleteSectors.isEmpty {
                        Text("Sectors without a recovered key are written as zeros.")
                            .font(.caption).foregroundStyle(Phreak.amber)
                    }
                    PrimaryActionButton(title: "Write to Slot \(targetSlot + 1) (resets slot)", systemImage: "square.and.arrow.down.on.square", tint: Phreak.cyan, disabled: busy) {
                        status = "Writing…"; busy = true
                        model.run {
                            defer { busy = false }
                            try await model.client.setActiveSlot(targetSlot)
                            try await model.client.initSlot(targetSlot, .hf, type: type)
                            var a = AntiColl()
                            a.uid = tag.uid; a.atqa = tag.atqa; a.sak = tag.sak; a.ats = tag.ats
                            try await model.client.setAntiColl(a)
                            try await model.client.mf1WriteDump(dump)
                            if !nick.isEmpty { try await model.client.setNick(targetSlot, .hf, nick) }
                            try await model.client.setReaderMode(false)
                            try await model.refresh()
                            status = "Slot \(targetSlot + 1) now emulates this card"
                        }
                    }
                }
            }

            if let tag, !dump.isEmpty {
                Section("5. Write onto a blank/magic tag") {
                    Picker("Method", selection: $blankMode) {
                        Text("Gen1a backdoor").tag(0)
                        Text("Keyed (normal write)").tag(1)
                    }.pickerStyle(.segmented)
                    if blankMode == 0 {
                        Text("Rewrites every block, block 0 included — works on a Gen1a magic card only, no keys needed.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Toggle("Write original access bytes too", isOn: $blankWriteAccess)
                        Text("Off (default) forces each trailer's ACL to ff0780 so the tag stays writable. On writes the recovered ACL back verbatim — could brick the sector if it's wrong.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    PrimaryActionButton(title: blankMode == 0 ? "Write to Gen1a Tag" : "Write to Tag (Keyed)",
                                         systemImage: "square.and.arrow.up.on.square", tint: Phreak.violet, disabled: busy) {
                        status = "Writing…"; busy = true
                        model.run {
                            defer { busy = false }
                            if blankMode == 0 {
                                try await model.client.gen1aWriteDump(dump)
                            } else {
                                let sectors = mf1SectorCount(type)
                                let keyA = (0..<sectors).map { found[$0]?.a }
                                let keyB = (0..<sectors).map { found[$0]?.b }
                                try await model.client.writeKeyedDump(dump, keyA: keyA, keyB: keyB, writeAccess: blankWriteAccess)
                            }
                            try await model.client.setReaderMode(false)
                            status = "Written to the tag on the antenna"
                        }
                    }
                }
            }

            if !status.isEmpty { OutputCard(title: "Status", tint: Phreak.cyan, text: status) }
        }
        .navigationTitle("Clone Card")
        .phreakBackground()
    }

    private func readDump(tag: HF14ATag) async throws -> [Data] {
        let blocks = mf1Blocks(type)
        var out = Array(repeating: Data(repeating: 0, count: 16), count: blocks)
        incompleteSectors = []
        for sector in 0..<mf1SectorCount(type) {
            status = "Reading sector \(sector + 1)/\(mf1SectorCount(type))…"
            let first = mf1SectorFirstBlock(sector), count = mf1SectorBlockCount(sector)
            let keyType: MfcKeyType, key: Data
            if let a = found[sector]?.a { keyType = .a; key = a }
            else if let b = found[sector]?.b { keyType = .b; key = b }
            else { incompleteSectors.append(sector); continue }
            var ok = true
            for b in first..<(first + count) {
                if let d = try? await model.client.mf1ReadOneBlock(block: UInt8(b), type: keyType, key: key), d.count == 16 {
                    out[b] = d
                } else {
                    ok = false
                }
            }
            if !ok { incompleteSectors.append(sector) }
            // merge the recovered keys into the trailer so the emulated card authenticates
            // with them (a reader masks key bytes it returns; the found keys are the real ones)
            let trailer = first + count - 1
            var t = [UInt8](out[trailer])
            if t.count == 16 {
                if let a = found[sector]?.a { t.replaceSubrange(0..<6, with: a) }
                if let b = found[sector]?.b { t.replaceSubrange(10..<16, with: b) }
                out[trailer] = Data(t)
            }
        }
        return out
    }

    private static func guessType(sak: UInt8) -> UInt16 {
        switch sak {
        case 0x09: return 1000  // Mini
        case 0x18: return 1003  // 4K
        case 0x08: return 1001  // 1K
        default: return 1001
        }
    }
}
