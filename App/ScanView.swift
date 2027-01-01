import ChameleonKit
import SwiftUI

struct ScanView: View {
    @EnvironmentObject var model: AppModel
    @State private var lines: [String] = []
    @State private var scanning = false
    @State private var lastTags: [HF14ATag] = []
    @State private var lockStatus = ""
    @State private var magicGenStatus = ""

    var body: some View {
        List {
            PhreakHeader(subtitle: "high frequency", tint: Phreak.cyan)
            scanHero
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            if !lines.isEmpty { OutputLinesCard(tint: Phreak.cyan, lines: lines) }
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
            Section {
                navRow("MFC Attacks (keys, darkside, dump)", "key.fill") { HfAttacksView() }
                navRow("MIFARE Dump (all sectors -> file)", "square.stack.3d.down.forward") { MfcDumpView() }
                navRow("Autopwn (MFC key recovery)", "bolt.fill") { AutopwnView() }
                navRow("Nested Attack", "arrow.triangle.branch") { NestedAttackView() }
                navRow("Darkside Attack", "bolt.shield") { DarksideAttackView() }
                navRow("mfkey32 (detection log -> PC commands)", "doc.text.magnifyingglass") { Mfkey32View() }
                navRow("Dictionary (save/load found keys)", "character.book.closed") { DictionaryView() }
                navRow("Raw 14A / Sniff", "waveform") { Hf14ARawView() }
                navRow("HF Trace (frame decode, auth trace, mfkey64)", "key.radiowaves.forward") { Hf14aTraceView() }
                navRow("Static Response (HF14A-4 / EMV)", "creditcard") { Hf14a4View() }
                navRow("MFU/NTAG (password-authed)", "tag.fill") { MfuNtagView() }
                navRow("HF Extras (14B/ST25TA/ST25TB/DESFire)", "square.stack.3d.up") { HfExtrasView() }
                navRow("Passport (ICAO 9303)", "person.text.rectangle") { PassportView() }
                navRow("Rejsekort", "tram.fill") { RejsekortView() }
            } header: { SectionLabel("Attacks & Raw Access", "bolt.shield", Phreak.red) }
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
}
