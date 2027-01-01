import SwiftUI
import ChameleonKit

// MARK: - MIFARE Classic full-card dump (Sailfish's MfcDumpPage.qml / mfcdump.cpp)
//
// Dictionary-only (default keys + the session's found-keys file): scans the
// tag, checks every sector against the dictionary in one mf1CheckKeysOfSectors
// call, then reads every block with whichever key (A or B) was found for its
// sector -- falling back to the other key on a failed read, and to all-zero
// bytes when neither key is known, exactly like mfcdump.cpp. The read-back
// trailer has its key bytes zeroed by the firmware, so known keys are
// substituted back in before display/save, matching addBlock()'s behavior.
// This does not escalate to darkside/nested for missing keys -- neither does
// the Sailfish feature it ports; AutopwnView already covers that escalation.

private struct MfcSectorDump: Identifiable {
    let sector: Int
    let text: String
    var id: Int { sector }
}

struct MfcDumpView: View {
    @EnvironmentObject var model: AppModel
    @State private var running = false
    @State private var status = ""
    @State private var sectors: [MfcSectorDump] = []

    var body: some View {
        Form {
            Section {
                Text("Dumps every sector using the default-key dictionary plus this session's "
                     + "found keys (no darkside/nested escalation -- use Autopwn first for a "
                     + "fully-locked card). Saves hf-mf-<uid>-dump.bin and -key.bin to Files.")
                    .font(.footnote).foregroundStyle(.secondary)
                PrimaryActionButton(title: running ? "Dumping…" : "Dump Card", systemImage: "square.stack.3d.down.forward",
                                     tint: Phreak.cyan, disabled: running) {
                    running = true
                    status = "Scanning"
                    sectors = []
                    model.run {
                        defer { running = false }
                        try await runDump()
                    }
                }
                if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.secondary) }
            }
            ForEach(sectors) { s in
                Section("Sector \(s.sector)") {
                    Mono(s.text)
                }
            }
        }
        .navigationTitle("MIFARE Dump")
        .phreakBackground()
    }

    private func runDump() async throws {
        let tags = try await model.client.scanHF14A()
        guard let tag = tags.first else { status = "No tag"; return }
        let (name, sectorCount) = mf1SizeFromSAK(tag.sak)
        status = "\(name), UID \(tag.uid.hex) -- checking keys…"

        var seen = Set(mf1DefaultKeys)
        let dictionary = mf1DefaultKeys + model.foundKeys.filter { seen.insert($0).inserted }
        let mask = mf1SectorMask(sectorCount)
        var keyA: [Int: Data] = [:], keyB: [Int: Data] = [:]
        for hit in try await model.client.mf1CheckKeysOfSectors(mask: mask, keys: dictionary) where hit.sector < sectorCount {
            if hit.type == .a { keyA[hit.sector] = hit.key } else { keyB[hit.sector] = hit.key }
        }
        model.addFoundKeys(keyA.values); model.addFoundKeys(keyB.values)

        var dump = Data()
        var missing = 0
        var keysA = Data(), keysB = Data()
        for sector in 0..<sectorCount {
            status = "Sector \(sector + 1) of \(sectorCount)"
            let kA = keyA[sector], kB = keyB[sector]
            keysA += kA ?? Data(repeating: 0xFF, count: 6)
            keysB += kB ?? Data(repeating: 0xFF, count: 6)

            let first = firstBlock(sector), count = blockCount(sector)
            var lines: [String] = []
            for i in 0..<count {
                let block = UInt8(first + i)
                var data: Data?
                if let kA { data = try? await model.client.mf1ReadOneBlock(block: block, type: .a, key: kA) }
                if data == nil, let kB { data = try? await model.client.mf1ReadOneBlock(block: block, type: .b, key: kB) }
                guard var b = data, b.count == 16 else {
                    missing += 1
                    dump += Data(count: 16)
                    lines.append(String(repeating: "-", count: 32))
                    continue
                }
                // Trailer block: firmware zeroes the key bytes on readback, put the
                // keys we authed with back in, same as Sailfish's addBlock().
                if i == count - 1 {
                    if let kA { b.replaceSubrange(0..<6, with: kA) }
                    if let kB { b.replaceSubrange(10..<16, with: kB) }
                }
                dump += b
                lines.append(b.hex + " " + ascii(b))
            }
            sectors.append(MfcSectorDump(sector: sector, text: lines.joined(separator: "\n")))
        }

        save(uid: tag.uid, dump: dump, keys: keysA + keysB, missing: missing)
    }

    private func firstBlock(_ s: Int) -> Int { s < 32 ? s * 4 : 128 + (s - 32) * 16 }
    private func blockCount(_ s: Int) -> Int { s < 32 ? 4 : 16 }

    private func ascii(_ d: Data) -> String {
        String(d.map { (32...126).contains($0) ? Character(UnicodeScalar($0)) : "." })
    }

    // Never overwrites: hf-mf-<uid>-dump.bin, then -001, -002, ...
    private func save(uid: Data, dump: Data, keys: Data, missing: Int) {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let base = "hf-mf-\(uid.hex)"
        var suffix = ""
        var n = 1
        while FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(base)-dump\(suffix).bin").path)
            || FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(base)-key\(suffix).bin").path) {
            suffix = String(format: "-%03d", n); n += 1
        }
        let dumpURL = dir.appendingPathComponent("\(base)-dump\(suffix).bin")
        let keyURL = dir.appendingPathComponent("\(base)-key\(suffix).bin")
        guard (try? dump.write(to: dumpURL)) != nil, (try? keys.write(to: keyURL)) != nil else {
            status = "Save failed"
            return
        }
        status = "Saved \(dumpURL.lastPathComponent)"
        if missing > 0 { status += " -- \(missing) block(s) unreadable, saved as zeros" }
    }
}
