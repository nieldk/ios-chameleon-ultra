import SwiftUI
import UIKit
import ChameleonKit
import UniformTypeIdentifiers

// MARK: - MIFARE Classic key recovery: Nested, Darkside, Autopwn.
//
// The acquire-side commands (mf1NestedAcquire, mf1DarksideAcquire, …) were already
// wired up elsewhere in the app; what was missing was the actual key-SOLVING math.
// That now runs on-device via MfcCrypto (a port of PM3's nested/darkside C tools —
// see ChameleonKit/Sources/CMfcCrypto). Hardnested and static-nested acquisition
// still work, but solving those still needs a PC with the CLI tools: hardnested's
// bruteforce is tuned with desktop-CPU bitslicing, and static-nested only matters
// for a specific backdoor card variant.

private func keyTableLine(_ sector: Int, _ type: MfcKeyType, _ key: Data) -> String {
    "sector \(sector) key\(type == .a ? "A" : "B"): \(key.hex)"
}

struct NestedAttackView: View {
    @EnvironmentObject var model: AppModel
    @State private var blockKnownHex = "00"
    @State private var keyKnownHex = "FFFFFFFFFFFF"
    @State private var knownType: MfcKeyType = .a
    @State private var blockTargetHex = "04"
    @State private var targetType: MfcKeyType = .a
    @State private var authuid: UInt32?
    @State private var dist: UInt32?
    @State private var samples: [NestedNt] = []
    @State private var candidates: [Data] = []
    @State private var status = ""

    var body: some View {
        Form {
            Section("Known key (any already-cracked sector)") {
                HexField(title: "Known block (1 byte hex)", text: $blockKnownHex)
                Picker("Known key type", selection: $knownType) {
                    Text("A").tag(MfcKeyType.a); Text("B").tag(MfcKeyType.b)
                }.pickerStyle(.segmented)
                HexField(title: "Known key (6 bytes hex)", text: $keyKnownHex)
            }
            Section("Target") {
                HexField(title: "Target block (1 byte hex)", text: $blockTargetHex)
                Picker("Target key type", selection: $targetType) {
                    Text("A").tag(MfcKeyType.a); Text("B").tag(MfcKeyType.b)
                }.pickerStyle(.segmented)
            }
            Section("Nonce distance") {
                PrimaryActionButton(title: "Detect NT Distance", systemImage: "ruler", tint: Phreak.cyan) {
                    model.run {
                        guard let bk = model.bytes(blockKnownHex, 1), let kk = model.bytes(keyKnownHex, 6) else { return }
                        let r = try await model.client.mf1DetectNtDist(blockKnown: bk[0], typeKnown: knownType, keyKnown: kk)
                        authuid = r.uid; dist = r.dist
                        status = "uid=\(String(format: "%08X", r.uid))  dist=\(r.dist)"
                    }
                }
                if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.secondary) }
            }
            Section("Nonces (acquire a few rounds before recovering)") {
                PrimaryActionButton(title: "Acquire Nonces", systemImage: "antenna.radiowaves.left.and.right",
                                     tint: Phreak.cyan, disabled: authuid == nil) {
                    model.run {
                        guard let bk = model.bytes(blockKnownHex, 1), let kk = model.bytes(keyKnownHex, 6),
                              let bt = model.bytes(blockTargetHex, 1) else { return }
                        let more = try await model.client.mf1NestedAcquire(
                            blockKnown: bk[0], typeKnown: knownType, keyKnown: kk,
                            blockTarget: bt[0], typeTarget: targetType)
                        samples += more
                    }
                }
                Text("\(samples.count) nonce sample(s) collected").font(.footnote).foregroundStyle(.secondary)
                PrimaryActionButton(title: "Recover Key", systemImage: "key.fill", tint: Phreak.cyan,
                                     disabled: authuid == nil || samples.isEmpty) {
                    guard let authuid, let dist else { return }
                    candidates = MfcCrypto.nestedRecover(authuid: authuid, dist: dist, samples: samples)
                    model.addFoundKeys(candidates)
                }
                PrimaryActionButton(title: "Clear Samples", systemImage: "trash", tint: Phreak.red, disabled: samples.isEmpty) {
                    samples = []; candidates = []
                }
            }
            if !candidates.isEmpty {
                OutputLinesCard(title: "Candidate Keys", tint: Phreak.cyan, lines: candidates.map { $0.hex })
            }
        }
        .navigationTitle("Nested Attack")
        .phreakBackground()
    }
}

struct DarksideAttackView: View {
    @EnvironmentObject var model: AppModel
    @State private var blockHex = "03"
    @State private var keyType: MfcKeyType = .a
    @State private var running = false
    @State private var status = ""
    @State private var candidates: [Data] = []

    var body: some View {
        Form {
            Section("Target (static or weak PRNG only — check Detect PRNG first)") {
                HexField(title: "Block (1 byte hex)", text: $blockHex)
                Picker("Key type", selection: $keyType) {
                    Text("A").tag(MfcKeyType.a); Text("B").tag(MfcKeyType.b)
                }.pickerStyle(.segmented)
            }
            Section {
                PrimaryActionButton(title: running ? "Running…" : "Run Darkside Attack",
                                     systemImage: "bolt.shield", tint: Phreak.red, disabled: running) {
                    guard let b = model.bytes(blockHex, 1) else { return }
                    running = true
                    status = "Acquiring…"
                    candidates = []
                    model.run {
                        defer { running = false }
                        var samples: [DarksideResult] = []
                        var first = true
                        // Mirrors the CLI's recover_key(): re-acquire and re-check after
                        // every round until a key pops out or we give up.
                        for round in 1...32 {
                            let (dsStatus, r) = try await model.client.mf1DarksideAcquire(
                                block: b[0], type: keyType, firstRecover: first, syncMax: 30)
                            first = false
                            if dsStatus == .cantFixNt {
                                status = "PRNG isn't static/weak — darkside doesn't apply to this tag"
                                return
                            }
                            guard let r else {
                                status = "Round \(round): \(dsStatus), retrying…"
                                continue
                            }
                            samples.append(r)
                            let found = MfcCrypto.darksideRecover(samples: samples)
                            if !found.isEmpty {
                                candidates = found
                                model.addFoundKeys(candidates)
                                status = "Recovered after \(round) round(s)"
                                return
                            }
                            status = "Round \(round): \(samples.count) sample(s), no key yet"
                        }
                        if candidates.isEmpty { status = "Gave up after 32 rounds — no key recovered" }
                    }
                }
            }
            if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.secondary) }
            if !candidates.isEmpty {
                OutputLinesCard(title: "Candidate Keys", tint: Phreak.red, lines: candidates.map { $0.hex })
            }
        }
        .navigationTitle("Darkside Attack")
        .phreakBackground()
    }
}

struct AutopwnView: View {
    @EnvironmentObject var model: AppModel
    @State private var running = false
    @State private var log: [String] = []
    @State private var found: [Int: Data] = [:]   // key index (sector*2 + 0/1 for A/B) -> key

    var body: some View {
        Form {
            Section {
                Text("Scans the card, checks the default-key dictionary and factory FF key, then "
                     + "escalates to darkside and (for weak-PRNG tags) nested — all on-device, no PC needed. "
                     + "Hardnested and static-nested tags still need the CLI on a computer.")
                    .font(.footnote).foregroundStyle(.secondary)
                PrimaryActionButton(title: running ? "Running…" : "Run Autopwn", systemImage: "bolt.fill",
                                     tint: Phreak.red, disabled: running) {
                    running = true
                    log = []
                    found = [:]
                    model.run {
                        defer { running = false }
                        try await runAutopwn()
                    }
                }
            }
            if !log.isEmpty { OutputLinesCard(title: "Progress", tint: Phreak.red, lines: log) }
            if !found.isEmpty {
                OutputLinesCard(title: "Found Keys", tint: Phreak.red,
                                lines: found.keys.sorted().map { idx in
                                    keyTableLine(idx / 2, idx % 2 == 0 ? .a : .b, found[idx]!)
                                })
            }
        }
        .navigationTitle("Autopwn")
        .phreakBackground()
    }

    private func runAutopwn() async throws {
        let tags = try await model.client.scanHF14A()
        guard let tag = tags.first else { log.append("No tag found"); return }
        let (name, sectorCount) = mf1SizeFromSAK(tag.sak)
        let total = sectorCount * 2
        log.append("Type: MIFARE Classic \(name), UID \(tag.uid.hex), SAK \(String(format: "%02X", tag.sak))")

        let ntLevel = try await model.client.mf1DetectPrng()
        log.append("PRNG: \(HfAttacksView.prngText(ntLevel))")

        // Default-key dictionary (mf1DefaultKeys, factory FF key first) plus any
        // keys recovered earlier this session and saved to the found-keys file.
        let mask = mf1SectorMask(sectorCount)
        var seen = Set(mf1DefaultKeys)
        let dict = mf1DefaultKeys + model.foundKeys.filter { seen.insert($0).inserted }
        if model.foundKeys.count > 0 { log.append("Dictionary: \(mf1DefaultKeys.count) default + \(model.foundKeys.count) found-key(s)") }
        for key in dict {
            if found.count >= total { break }
            let hits = try await model.client.mf1CheckKeysOfSectors(mask: mask, keys: [key])
            for h in hits where h.sector < sectorCount {
                found[h.sector * 2 + (h.type == .a ? 0 : 1)] = h.key
            }
        }
        model.addFoundKeys(found.values)
        log.append("Dictionary pass: \(found.count)/\(total) keys found")
        if found.count == total { log.append("All keys found"); return }

        if found.isEmpty {
            log.append("No keys yet — trying darkside on block 3 key A…")
            var samples: [DarksideResult] = []
            var first = true
            for round in 1...32 {
                let (status, r) = try await model.client.mf1DarksideAcquire(block: 0x03, type: .a, firstRecover: first, syncMax: 30)
                first = false
                if status == .cantFixNt { log.append("Darkside: PRNG not static, skipping"); break }
                guard let r else { continue }
                samples.append(r)
                let keys = MfcCrypto.darksideRecover(samples: samples)
                if let key = keys.first {
                    log.append("Darkside recovered a key after \(round) round(s)")
                    let hits = try await model.client.mf1CheckKeysOfSectors(mask: mask, keys: [key])
                    for h in hits where h.sector < sectorCount {
                        found[h.sector * 2 + (h.type == .a ? 0 : 1)] = h.key
                    }
                    model.addFoundKeys(found.values)
                    break
                }
            }
            if found.isEmpty {
                log.append(ntLevel == 0
                    ? "Darkside failed — static-nested (backdoor card) would be the next step, not available on iOS yet"
                    : "Darkside failed")
                return
            }
        }

        if found.count < total {
            if ntLevel == 1 {
                log.append("Some keys found — running nested for the rest…")
                guard let (knownIdx, knownKey) = found.first else { return }
                let knownBlock = UInt8((knownIdx / 2) * 4)
                let knownType: MfcKeyType = knownIdx % 2 == 0 ? .a : .b
                let dnt = try await model.client.mf1DetectNtDist(blockKnown: knownBlock, typeKnown: knownType, keyKnown: knownKey)
                for idx in 0..<total where found[idx] == nil {
                    let targetBlock = UInt8((idx / 2) * 4)
                    let targetType: MfcKeyType = idx % 2 == 0 ? .a : .b
                    var samples: [NestedNt] = []
                    var recoveredKey: Data?
                    for _ in 1...6 {
                        let more = try await model.client.mf1NestedAcquire(
                            blockKnown: knownBlock, typeKnown: knownType, keyKnown: knownKey,
                            blockTarget: targetBlock, typeTarget: targetType)
                        samples += more
                        let keys = MfcCrypto.nestedRecover(authuid: dnt.uid, dist: dnt.dist, samples: samples)
                        if keys.count == 1 { recoveredKey = keys[0]; break }
                    }
                    if let recoveredKey {
                        found[idx] = recoveredKey
                        let hits = try await model.client.mf1CheckKeysOfSectors(mask: mask, keys: [recoveredKey])
                        for h in hits where h.sector < sectorCount {
                            found[h.sector * 2 + (h.type == .a ? 0 : 1)] = h.key
                        }
                        model.addFoundKeys(found.values)
                    }
                }
            } else if ntLevel == 2 {
                log.append("Hard/random PRNG — hardnested would be next, not available on iOS yet")
            }
        }
        log.append("Final: \(found.count)/\(total) keys found")
    }
}

// MARK: - mfkey32 — detection log -> PC commands
//
// Enable detection logging (MF1View's "Log authentications" toggle), let a real
// reader authenticate against the emulated card, then generate mfkey32v2 command
// lines to run on a PC. The app doesn't solve mfkey32 on-device — neither does the
// Sailfish client; it only produces nt/nr/ar pairs for the `mfkey32v2` CLI tool.
//
// Note: the firmware's nfc_tag_mf1_auth_log_t (nfc_mf1.h) is a PACKED 18-byte
// struct — block(1) + flags(1) + uid(4) + nt(4) + nr(4) + ar(4) — confirmed against
// current upstream. ChameleonKit's mf1DetectionLog() already parses it correctly;
// only non-nested entries carry a usable mfkey32v2 pair.
struct Mfkey32View: View {
    @EnvironmentObject var model: AppModel
    @State private var entryCount: UInt32?
    @State private var log: [MF1Auth] = []
    @State private var commands: [String] = []
    @State private var status = "No log read yet."

    var body: some View {
        Form {
            Section {
                Text("Enable \"Log authentications\" in MIFARE Classic settings, let a real reader "
                     + "authenticate against the emulated card, then read the log here to generate "
                     + "mfkey32v2 command lines to run on a PC.")
                    .font(.footnote).foregroundStyle(.secondary)
                PrimaryActionButton(title: "Get Log Count", systemImage: "number", tint: Phreak.cyan) {
                    model.run {
                        let d = [UInt8](try await model.client.send(.mf1DetectionCount).data)
                        guard d.count >= 4 else { return }
                        entryCount = (UInt32(d[0]) << 24) | (UInt32(d[1]) << 16) | (UInt32(d[2]) << 8) | UInt32(d[3])
                    }
                }
                if let entryCount { Text("\(entryCount) record(s) in log").font(.footnote).foregroundStyle(.secondary) }
                PrimaryActionButton(title: "Read Log & Build Commands", systemImage: "list.bullet.rectangle", tint: Phreak.cyan) {
                    model.run {
                        log = try await model.client.mf1DetectionLog()
                        buildCommands()
                    }
                }
            }
            Section("Status") {
                Text(status).font(.footnote).foregroundStyle(.secondary)
            }
            if !commands.isEmpty {
                OutputLinesCard(title: "PC Commands — mfkey32v2", tint: Phreak.cyan, lines: commands)
                PrimaryActionButton(title: "Copy All Commands", systemImage: "doc.on.clipboard", tint: Phreak.cyan) {
                    UIPasteboard.general.string = commands.joined(separator: "\n")
                    status = "\(commands.count) command(s) copied to clipboard"
                }
            }
        }
        .navigationTitle("mfkey32")
        .phreakBackground()
    }

    private func buildCommands() {
        let nonNested = log.filter { !$0.nested }
        let nestedCount = log.count - nonNested.count

        let uniqueNt = Set(log.map { $0.nt })
        let prngStuck = uniqueNt.count == 1 && log.count > 1

        var groups: [String: [MF1Auth]] = [:]
        for e in nonNested {
            let key = "\(e.uid.hex)-\(e.block)-\(e.keyB ? "B" : "A")"
            groups[key, default: []].append(e)
        }

        commands = groups.values.compactMap { g -> String? in
            guard g.count >= 2 else { return nil }
            let a = g[0], b = g[1]
            return "# Blk \(a.block) Key \(a.keyB ? "B" : "A") | uid=\(a.uid.hex) | \(g.count) non-nested record(s)\n"
                 + "mfkey32v2 \(a.uid.hex) \(a.nt.hex) \(a.nr.hex) \(a.ar.hex) \(b.nt.hex) \(b.nr.hex) \(b.ar.hex)"
        }.sorted()

        var summary = "\(log.count) record(s) total: \(nonNested.count) non-nested, \(nestedCount) nested  |  \(uniqueNt.count) unique nt value(s)"
        if prngStuck {
            summary += "\n⚠ PRNG stuck: every session produced the same nt=\(log.first?.nt.hex ?? "?")."
                     + " mfkey32v2 needs two distinct sessions — clear the log, power-cycle, and re-authenticate."
        } else if nestedCount > 0 && nonNested.isEmpty {
            summary += "\n⚠ All records are nested (secondary) authentications. Capture the FIRST"
                     + " authentication to each sector: clear the log, then present the card as the reader first powers on."
        } else if commands.isEmpty {
            summary += "\nNeed at least 2 non-nested records for the same uid/block/key to form a pair."
        }
        status = summary
    }
}

// MARK: - Dictionary: save/load found keys, check a tag against the merged dictionary
//
// Mirrors the Sailfish app's "chameleon-found.keys" workflow: keys recovered by
// Autopwn/Nested/Darkside are collected in AppModel.foundKeys for the rest of the
// session; this screen persists them to disk and lets a loaded file's keys (or
// another client's export, since the file format is the same) be checked against
// a tag directly.
struct DictionaryView: View {
    @EnvironmentObject var model: AppModel
    @State private var status = ""
    @State private var checkResults: [String] = []
    @State private var checking = false
    @State private var showDictImporter = false

    private var dictionary: [Data] {
        var seen = Set(mf1DefaultKeys)
        return mf1DefaultKeys + model.foundKeys.filter { seen.insert($0).inserted }
    }

    var body: some View {
        Form {
            Section("Dictionary") {
                Text("\(mf1DefaultKeys.count) default key(s) + \(model.foundKeys.count) found key(s) "
                     + "= \(dictionary.count) total").font(.footnote).foregroundStyle(.secondary)
                if !model.foundKeys.isEmpty {
                    OutputLinesCard(title: "Found This Session", tint: Phreak.cyan,
                                    lines: model.foundKeys.sorted { $0.hex < $1.hex }.map { $0.hex })
                }
            }
            Section("Found Keys File") {
                PrimaryActionButton(title: "Save Found Keys", systemImage: "square.and.arrow.down",
                                     tint: Phreak.cyan, disabled: model.foundKeys.isEmpty) {
                    let ok = model.saveFoundKeys()
                    status = ok ? "\(model.foundKeys.count) key(s) saved to chameleon-found.keys"
                                 : "Save failed"
                }
                PrimaryActionButton(title: "Load Found Keys File", systemImage: "square.and.arrow.up", tint: Phreak.cyan) {
                    let loaded = model.loadFoundKeys()
                    status = loaded.isEmpty
                        ? "No found-keys file yet — save found keys first"
                        : "\(loaded.count) key(s) loaded and merged into the dictionary"
                }
                PrimaryActionButton(title: "Clear Session Found Keys", systemImage: "trash", tint: Phreak.red,
                                     disabled: model.foundKeys.isEmpty) {
                    model.foundKeys = []
                    status = "Session found keys cleared"
                }
                if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.secondary) }
            }
            Section("Import Dictionary File") {
                PrimaryActionButton(title: "Import .dic / .keys File", systemImage: "doc.badge.plus", tint: Phreak.cyan) {
                    showDictImporter = true
                }
                Text("One 12-char hex key per line; # starts a comment. Same format as the PM3/CLI .dic files.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Check Tag Against Dictionary") {
                PrimaryActionButton(title: checking ? "Checking…" : "Check All Sectors", systemImage: "key.viewfinder",
                                     tint: Phreak.cyan, disabled: checking) {
                    checking = true
                    checkResults = []
                    model.run {
                        defer { checking = false }
                        let tags = try await model.client.scanHF14A()
                        guard let tag = tags.first else { checkResults = ["No tag found"]; return }
                        let (name, sectorCount) = mf1SizeFromSAK(tag.sak)
                        let mask = mf1SectorMask(sectorCount)
                        var found: [Int: Data] = [:]
                        for key in dictionary {
                            let hits = try await model.client.mf1CheckKeysOfSectors(mask: mask, keys: [key])
                            for h in hits where h.sector < sectorCount {
                                found[h.sector * 2 + (h.type == .a ? 0 : 1)] = h.key
                            }
                        }
                        model.addFoundKeys(found.values)
                        checkResults = ["\(name), UID \(tag.uid.hex) — \(found.count)/\(sectorCount * 2) keys found"]
                            + found.keys.sorted().map { keyTableLine($0 / 2, $0 % 2 == 0 ? .a : .b, found[$0]!) }
                    }
                }
            }
            if !checkResults.isEmpty { OutputLinesCard(title: "Result", tint: Phreak.cyan, lines: checkResults) }
        }
        .navigationTitle("Dictionary")
        .phreakBackground()
        .fileImporter(isPresented: $showDictImporter, allowedContentTypes: [.plainText, .data, .item], allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first,
                  url.startAccessingSecurityScopedResource() else { return }
            defer { url.stopAccessingSecurityScopedResource() }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                status = "Couldn't read \(url.lastPathComponent)"
                return
            }
            let keys = Self.parseDicFile(text)
            model.addFoundKeys(keys)
            status = keys.isEmpty ? "No valid 12-hex-char keys found in \(url.lastPathComponent)"
                                   : "\(keys.count) key(s) imported from \(url.lastPathComponent) and merged into the dictionary"
        }
    }

    /// Parses PM3/CLI-style .dic/.keys files (software/script/cli_core.py's
    /// load_dic_file): one 12-char hex key per line, `#` starts a comment
    /// (inline or whole-line), blank/invalid lines ignored.
    static func parseDicFile(_ text: String) -> [Data] {
        var seen = Set<Data>()
        var out: [Data] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.split(separator: "#", maxSplits: 1).first.map(String.init)?
                .trimmingCharacters(in: .whitespaces) ?? ""
            guard line.count == 12, line.allSatisfy({ $0.isHexDigit }), let d = Data(hex: line) else { continue }
            if seen.insert(d).inserted { out.append(d) }
        }
        return out
    }
}
