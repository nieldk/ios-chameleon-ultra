import ChameleonKit
import SwiftUI

struct ScanView: View {
    @EnvironmentObject var model: AppModel
    @State private var lines: [String] = []
    @State private var scanning = false
    @State private var lastTags: [HF14ATag] = []
    @State private var lockStatus = ""
    @State private var magicGenStatus = ""

    // Multi-tag enum (mixed MIFARE Classic / DESFire / EMV fields) -- matches
    // HfScanPage.qml's "Enum Tags" button: a fresh scan, then for each card
    // in turn (locking UID-select to it first when more than one tag is in
    // the field) probe MIFARE support, PRNG class, and magic-gen variant,
    // unlocking before moving to the next card. Deliberately separate state
    // from lastTags/lockStatus/magicGenStatus above -- Sailfish keeps these
    // two flows (plain scan vs. enum-and-probe) independent too.
    private struct HfEnumInfo: Equatable { var mifare = false; var prng = ""; var magic = "" }
    @State private var enumCards: [HF14ATag] = []
    @State private var enumInfo: [HfEnumInfo] = []
    @State private var enumRunning = false
    @State private var enumIndex = -1     // -1 = no probe in progress
    @State private var enumPhase = ""     // "locking" | "support" | "prng" | "magic" | "unlocking"

    var body: some View {
        List {
            PhreakHeader(subtitle: "high frequency", tint: Phreak.cyan)
            scanHero
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            if !lines.isEmpty { OutputLinesCard(tint: Phreak.cyan, lines: lines) }
            enumSection
            if !lastTags.isEmpty {
                Section {
                    ForEach(Array(lastTags.enumerated()), id: \.offset) { _, tag in
                        Button("Identify Magic Gen -- \(tag.uid.hex)") {
                            model.run {
                                // Only pass a target UID when disambiguating among
                                // several tags -- matches HfScanPage.qml's own
                                // page.enumCards.length > 1 ? c.uid : "" choice,
                                // which lets the single-tag case trust an ACK alone.
                                let target = lastTags.count > 1 ? tag.uid : nil
                                // sak/atqa only matter when target != nil (they're
                                // what identifyMagicGen locks the UID-select to for
                                // its gen3/gen4 auto-select probes, so a different
                                // magic card elsewhere in a multi-tag field can't
                                // get attributed to *this* tag's UID) -- harmless
                                // to always pass them.
                                let gen = try await model.client.identifyMagicGen(targetUid: target, sak: tag.sak, atqa: tag.atqa)
                                magicGenStatus = gen.map { "\(tag.uid.hex): \($0.rawValue)" } ?? "\(tag.uid.hex): not a recognized magic card"
                            }
                        }
                    }
                    if !magicGenStatus.isEmpty { Text(magicGenStatus).font(.footnote).foregroundStyle(.secondary) }
                } header: {
                    SectionLabel("Magic Card Identification", "wand.and.stars", Phreak.violet)
                } footer: {
                    Text("Probes for Gen1a, Gen4/GDM, Gen3 and Gen4/GTU backdoor variants, in that order, stopping at the first match.")
                }
            }
            if lastTags.count > 1 {
                Section {
                    ForEach(Array(lastTags.enumerated()), id: \.offset) { _, tag in
                        Button("Lock to UID \(tag.uid.hex)") {
                            model.run {
                                try await model.client.hf14aLockUid(uid: tag.uid, sak: tag.sak, atqa: tag.atqa)
                                lockStatus = "Locked to \(tag.uid.hex) -- clear it when done"
                            }
                        }
                    }
                    if !lockStatus.isEmpty {
                        Text(lockStatus).font(.footnote).foregroundStyle(.secondary)
                        Button("Clear UID Lock", role: .destructive) {
                            model.run {
                                try await model.client.hf14aUnlockUid()
                                lockStatus = ""
                            }
                        }
                    }
                } header: {
                    SectionLabel("Multiple Tags -- Pin One", "target", Phreak.amber)
                } footer: {
                    Text("Pins scan/raw-mode tag selection to one UID so attacks don't land on a different tag when more than one is in the field. Global firmware state -- always clear it when done.")
                }
            }
            // Every nav row below used to sit bare at the List root, outside any
            // Section -- the same bug ConnectView had: .phreakBackground()'s
            // cascaded listRowBackground doesn't reliably reach a row that isn't
            // inside a Section, so these rendered with the plain system style
            // instead of the app's dark card background. Wrapping each group in
            // its own Section (as every other screen already does) fixes it.
            Section {
                navRow("Clone MIFARE Classic to Slot", "doc.on.doc") { CloneMfcView() }
            } header: { SectionLabel("Store a Card", "doc.on.doc", Phreak.cyan) }
            attacksSection
            Section {
                navRow("Advanced / Standalone (GDB, Logic, DebugLog, …)", "terminal") { AdvancedView() }
            } header: { SectionLabel("Standalone", "cpu", Phreak.violet) }
        }
        .navigationTitle("HF")
        .phreakBackground()
    }

    @ViewBuilder
    private func navRow<D: View>(_ title: String, _ icon: String, @ViewBuilder _ dest: () -> D) -> some View {
        NavigationLink { dest() } label: { Label(title, systemImage: icon).foregroundStyle(Phreak.red) }
    }

    // A 14-row flat list here read as a wall of near-identical red rows, out
    // of step with Device's Tools grid. Same destinations, grid layout. Own
    // @ViewBuilder property for the same type-checker reason as scanHero/enumSection.
    //
    // Was 14 closure-based `NavigationLink { dest() } label: {}` siblings
    // (first via LazyVGrid, then via an eager Grid -- neither mattered).
    // Confirmed on-device: *every* tile pushed the same destination
    // (Rejsekort, the last one). That's the known SwiftUI regression where
    // multiple closure-based NavigationLinks as direct siblings in one
    // container can coalesce onto a single destination. Value-based
    // navigation (NavigationLink(value:) + .navigationDestination(for:)
    // below) doesn't share that failure mode -- one central resolver builds
    // the destination from the tapped value instead of 14 separate stored
    // closures.
    @ViewBuilder
    private var attacksSection: some View {
        Section {
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    attackTile("MFC Attacks", "key.fill", .mfcAttacks)
                    attackTile("MIFARE Dump", "square.stack.3d.down.forward", .mfcDump)
                }
                GridRow {
                    attackTile("Autopwn", "bolt.fill", .autopwn)
                    attackTile("Nested Attack", "arrow.triangle.branch", .nestedAttack)
                }
                GridRow {
                    attackTile("Darkside", "bolt.shield", .darkside)
                    attackTile("mfkey32", "doc.text.magnifyingglass", .mfkey32)
                }
                GridRow {
                    attackTile("Dictionary", "character.book.closed", .dictionary)
                    attackTile("Raw 14A / Sniff", "waveform", .raw14a)
                }
                GridRow {
                    attackTile("HF Trace", "key.radiowaves.forward", .hfTrace)
                    attackTile("Static Response", "creditcard", .staticResponse)
                }
                GridRow {
                    attackTile("MFU/NTAG", "tag.fill", .mfuNtag)
                    attackTile("HF Extras", "square.stack.3d.up", .hfExtras)
                }
                GridRow {
                    attackTile("Passport", "person.text.rectangle", .passport)
                    attackTile("Rejsekort", "tram.fill", .rejsekort)
                }
            }
            .padding(.vertical, 4)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        } header: { SectionLabel("Attacks & Raw Access", "bolt.shield", Phreak.red) }
        .navigationDestination(for: HfAttackDestination.self) { hfAttackDestinationView($0) }
    }

    private func attackTile(_ title: String, _ icon: String, _ value: HfAttackDestination) -> some View {
        NavigationLink(value: value) { GridTileLabel(title: title, systemImage: icon, tint: Phreak.red) }
    }

    // Split out of `body` -- a Section this size (button + ForEach + per-row
    // conditionals) inlined directly in the List made the whole `body`
    // expression too much for the type-checker to solve in reasonable time
    // (CI build failure: "the compiler is unable to type-check this
    // expression in reasonable time"). A separate @ViewBuilder property
    // gives it its own, much smaller expression to solve.
    @ViewBuilder
    private var enumSection: some View {
        Section {
            Button {
                runEnum()
            } label: {
                Label("Enum Tags", systemImage: "square.stack.3d.up.badge.a")
            }
            .disabled(enumRunning)
            ForEach(Array(enumCards.enumerated()), id: \.offset) { idx, tag in
                enumCardRow(idx, tag)
            }
        } header: {
            SectionLabel("Enum (multi-tag)", "square.stack.3d.up.badge.a", Phreak.cyan)
        } footer: {
            Text("Scans, then for each tag probes MIFARE support, PRNG class and magic-gen variant -- locking UID-select to each card in turn when more than one tag is in the field.")
        }
    }

    // Plain (non-ViewBuilder) helper: computing this inline inside the
    // ViewBuilder function below (an array literal of ternaries feeding
    // compactMap, inside an `if`, inside a VStack) was the second "unable to
    // type-check this expression in reasonable time" CI failure -- the
    // builder was trying to solve that inference *and* the view composition
    // together. Moving the string logic out to ordinary Swift removes that
    // combination entirely.
    private func enumSummaryLine(_ idx: Int) -> String? {
        guard idx < enumInfo.count else { return nil }
        let info = enumInfo[idx]
        var parts: [String] = []
        if info.mifare { parts.append("MIFARE Classic") }
        if !info.prng.isEmpty { parts.append("PRNG: " + info.prng) }
        if !info.magic.isEmpty { parts.append("Magic: " + info.magic) }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: "  \u{2022}  ")
    }

    private func enumCardSubtitle(_ tag: HF14ATag) -> String {
        "SAK 0x" + String(format: "%02X", tag.sak) + "  ATQA " + tag.atqa.hex
            + (tag.ats.isEmpty ? "" : "  ATS " + tag.ats.hex)
    }

    @ViewBuilder
    private func enumCardRow(_ idx: Int, _ tag: HF14ATag) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Tag \(idx + 1) / \(enumCards.count)").font(.subheadline.weight(.semibold))
            Text(tag.uid.hex).font(.system(.body, design: .monospaced))
            Text(enumCardSubtitle(tag)).font(.caption).foregroundStyle(.secondary)
            if let summary = enumSummaryLine(idx) {
                Text(summary).font(.footnote).foregroundStyle(.secondary)
            }
            if enumIndex == idx {
                Text("Probing (\(enumPhase))…").font(.footnote.italic()).foregroundStyle(Phreak.cyan)
            }
        }
        .padding(.vertical, 2)
    }

    // "Ready to Scan" hero card: status glyph, then the two scan actions as
    // one primary button + one secondary, matching the dashboard scan panel.
    private var scanHero: some View {
        CardSurface {
            VStack(spacing: 14) {
                Image(systemName: scanning ? "antenna.radiowaves.left.and.right" : "wave.3.right.circle")
                    .font(.system(size: 34))
                    .foregroundStyle(Phreak.cyan)
                Text(scanning ? "Scanning…" : "Ready to Scan")
                    .font(.title3.weight(.bold))
                Text("Place a card on the device to scan")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                PrimaryActionButton(title: "Scan HF 14A", systemImage: "antenna.radiowaves.left.and.right", tint: Phreak.cyan, disabled: scanning) {
                    scanning = true
                    lines = []
                    model.run {
                        defer { scanning = false }
                        let tags = try await model.client.scanHF14A()
                        lastTags = tags
                        lines = tags.map {
                            "UID \($0.uid.hex)  ATQA \($0.atqa.hex)  SAK \(String(format: "%02X", $0.sak))"
                                + ($0.ats.isEmpty ? "" : "  ATS \($0.ats.hex)")
                        }
                    }
                }
                Button {
                    model.run {
                        let (atqb, attrib) = try await model.client.hf14bScan()
                        lines = ["14B ATQB \(atqb.hex)" + (attrib.map { "  Attrib \(String(format: "%02X", $0))" } ?? "")]
                    }
                } label: {
                    Text("Scan HF 14B").font(.subheadline.weight(.medium))
                }
                .foregroundStyle(Phreak.cyan)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }

    // Matches HfScanPage.qml's startCardProbe/advanceToNextCard/advanceMagicProbe
    // + onMf1SupportResult/onMf1PrngResult/onMagicGenDetected/onHf14aLockUidResult
    // callback chain, collapsed into one straight-line async sequence (safe here
    // since Client's BLE calls already serialize on the MainActor -- there's no
    // concurrent-command hazard the QML's event-driven chaining existed to avoid).
    //
    // Per card, in order: lock to its UID (only when >1 tag, so scan/raw-mode
    // tag selection can't drift to a different tag mid-probe) -> mf1DetectSupport
    // -> mf1DetectPrng (only if MIFARE-supported) -> identifyMagicGen -> unlock
    // (only when >1 tag). A single card's step failing (e.g. a lock the firmware
    // rejects) zeroes that card's remaining info and moves on to the next card
    // rather than aborting the whole enum -- matches the firmware's own per-tag
    // fault tolerance in cmd_processor_hf14a_enum ("a single tag's steps failing
    // only zeroes that tag's atqa/ats and moves to the next -- it does not abort
    // the rest of the batch") and the QML's onHf14aLockUidResult(ok=false) ->
    // advanceToNextCard() path.
    private func runEnum() {
        enumRunning = true
        enumCards = []
        enumInfo = []
        enumIndex = -1
        enumPhase = ""
        model.run {
            defer { enumRunning = false; enumIndex = -1; enumPhase = "" }
            let tags = try await model.client.hf14aEnum(wantInfo: true)
            enumCards = tags
            enumInfo = tags.map { _ in HfEnumInfo() }
            let multi = tags.count > 1
            for idx in tags.indices {
                enumIndex = idx
                let tag = tags[idx]
                do {
                    if multi {
                        enumPhase = "locking"
                        try await model.client.hf14aLockUid(uid: tag.uid, sak: tag.sak, atqa: tag.atqa)
                    }
                    enumPhase = "support"
                    let supported = try await model.client.mf1DetectSupport()
                    enumInfo[idx].mifare = supported
                    if supported {
                        enumPhase = "prng"
                        let p = try await model.client.mf1DetectPrng()
                        enumInfo[idx].prng = HfAttacksView.prngText(p)
                    }
                    enumPhase = "magic"
                    let gen = try await model.client.identifyMagicGen(
                        targetUid: multi ? tag.uid : nil, sak: tag.sak, atqa: tag.atqa)
                    enumInfo[idx].magic = gen?.rawValue ?? ""
                    if multi {
                        enumPhase = "unlocking"
                        try await model.client.hf14aUnlockUid()
                    }
                } catch {
                    // This card's turn failed partway through -- leave whatever
                    // info it already gathered and move on to the next card
                    // rather than losing the rest of the batch.
                    continue
                }
            }
        }
    }
}

/// Destinations for the "Attacks & Raw Access" grid (see ScanView.attacksSection).
/// A plain Hashable enum resolved by a single .navigationDestination(for:) --
/// deliberately NOT 14 separate closure-based NavigationLinks, which is what
/// coalesced every tile onto the same (last) destination on-device.
private enum HfAttackDestination: Hashable {
    case mfcAttacks, mfcDump, autopwn, nestedAttack, darkside, mfkey32, dictionary
    case raw14a, hfTrace, staticResponse, mfuNtag, hfExtras, passport, rejsekort
}

@ViewBuilder
private func hfAttackDestinationView(_ d: HfAttackDestination) -> some View {
    switch d {
    case .mfcAttacks: HfAttacksView()
    case .mfcDump: MfcDumpView()
    case .autopwn: AutopwnView()
    case .nestedAttack: NestedAttackView()
    case .darkside: DarksideAttackView()
    case .mfkey32: Mfkey32View()
    case .dictionary: DictionaryView()
    case .raw14a: Hf14ARawView()
    case .hfTrace: Hf14aTraceView()
    case .staticResponse: Hf14a4View()
    case .mfuNtag: MfuNtagView()
    case .hfExtras: HfExtrasView()
    case .passport: PassportView()
    case .rejsekort: RejsekortView()
    }
}
