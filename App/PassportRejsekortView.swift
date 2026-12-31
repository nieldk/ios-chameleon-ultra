import SwiftUI
import ChameleonKit

/// ICAO 9303 ePassport / eID reading over ISO14443-B/T=CL, via the device's
/// reader-mode BAC/PACE commands.
struct PassportView: View {
    @EnvironmentObject var model: AppModel
    @State private var kencHex = String(repeating: "00", count: 16)
    @State private var kmacHex = String(repeating: "00", count: 16)
    @State private var output = ""

    var body: some View {
        Form {
            Section("BAC session keys (derived from the MRZ, 16 bytes each)") {
                Text("Derive K_enc/K_mac from the document number, DOB and expiry per ICAO 9303 Appendix D, then paste them here — the app does not read the MRZ itself.")
                    .font(.footnote).foregroundStyle(.secondary)
                HexField(title: "K_enc", text: $kencHex)
                HexField(title: "K_mac", text: $kmacHex)
                PrimaryActionButton(title: "Run BAC Against Nearby Passport", systemImage: "person.text.rectangle", tint: Phreak.cyan) {
                    model.run {
                        guard let kenc = model.bytes(kencHex, 16), let kmac = model.bytes(kmacHex, 16) else { return }
                        var rndIfd = Data(count: 8); for i in 0..<8 { rndIfd[i] = UInt8.random(in: 0...255) }
                        var kIfd = Data(count: 16); for i in 0..<16 { kIfd[i] = UInt8.random(in: 0...255) }
                        let r = try await model.client.hf14b4EmrtdBac(kenc: kenc, kmac: kmac, rndIfd: rndIfd, kIfd: kIfd)
                        output = r.result == 1
                            ? "BAC OK, ATQB \(r.atqb.hex)\nK_ICC \(r.kIcc.hex)"
                            : "BAC failed (select \(r.selectAidSw.hex), auth \(r.extAuthSw.hex))"
                    }
                }
            }
            Section("Read DG1 (after a successful BAC)") {
                PrimaryActionButton(title: "Select + Read DG1", systemImage: "doc.text", tint: Phreak.cyan) {
                    model.run {
                        let r = try await model.client.hf14b4EmrtdSm(op: 2, fileId: 0x0101, offset: 0, length: 256)
                        output = r.ok ? r.data.hex : "SM failed, SW=\(String(format: "%04X", r.sw))"
                    }
                }
            }
            if !output.isEmpty { OutputCard(tint: Phreak.cyan, text: output) }
        }
        .navigationTitle("Passport (ICAO 9303)")
        .phreakBackground()
    }
}

/// Rejsekort (Danish Calypso-based transit card) — thin ISO14443-B reader-APDU
/// wrapper; the card itself uses the Calypso application the Danish operators issue.
/// Rejsekort (Danish travel card) reader. This is a MIFARE Classic card read
/// over ISO14443-A, NOT Calypso/ISO14443-B — ported directly from the
/// Sailfish app's qml/pages/RejsekortPage.qml (reverse-engineered from the
/// operator's own decompiled Android app), via ChameleonKit's decodeRejsekort.
/// An earlier version of this screen scanned 14B and tried a Calypso AID
/// select, which is simply the wrong card technology for this card.
struct RejsekortView: View {
    @EnvironmentObject var model: AppModel
    @State private var uid = ""
    @State private var card: RejsekortCard?
    @State private var missingBlocks: [String] = []
    @State private var status = ""

    var body: some View {
        Form {
            PhreakHeader(subtitle: "MIFARE Classic · 18 blocks, 3 keys", tint: Phreak.cyan)
            Section {
                PrimaryActionButton(title: "Scan Rejsekort", systemImage: "tram.fill", tint: Phreak.cyan) {
                    model.run { try await readCard() }
                }
                if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.secondary) }
            } header: { SectionLabel("Read", "antenna.radiowaves.left.and.right", Phreak.cyan) }

            if let card {
                Section {
                    if !uid.isEmpty { LabeledContent("UID", value: uid) }
                    if !card.cardNumber.isEmpty { LabeledContent("Card number", value: card.cardNumber) }
                    if !card.balance.isEmpty { LabeledContent("Balance", value: card.balance) }
                    if !card.cardStatus.isEmpty { LabeledContent("Status", value: card.cardStatus) }
                    if !card.expiry.isEmpty { LabeledContent("Expires", value: card.expiry) }
                } header: { SectionLabel("Card", "creditcard", Phreak.violet) }

                if !card.trips.isEmpty {
                    Section {
                        ForEach(Array(card.trips.enumerated()), id: \.offset) { _, trip in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(trip.action).font(.subheadline.bold())
                                    Spacer()
                                    if !trip.priceStr.isEmpty {
                                        Text(trip.priceStr)
                                            .foregroundStyle(trip.coDate.isEmpty && trip.action.contains("Check-in") ? Phreak.red : (trip.action.contains("Top-up") ? Phreak.amber : Phreak.green))
                                    }
                                }
                                if !trip.ciDate.isEmpty {
                                    Text("\(trip.ciDate) \(trip.ciTime)" + (trip.ciLoc != 0 ? " · \(rejsekortLocationName(trip.ciLoc))" : ""))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                if !trip.coDate.isEmpty {
                                    Text("→ \(trip.coDate) \(trip.coTime)" + (trip.coLoc != 0 ? " · \(rejsekortLocationName(trip.coLoc))" : ""))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                if trip.operatorAID != 0, !rejsekortOperatorName(trip.operatorAID).isEmpty {
                                    Text(rejsekortOperatorName(trip.operatorAID)).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    } header: { SectionLabel("Trips", "clock.arrow.circlepath", Phreak.green) }
                }
            }

            if !missingBlocks.isEmpty {
                Section {
                    Text("Could not read: \(missingBlocks.joined(separator: ", ")). Fields depending on those blocks may be blank.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Rejsekort")
        .phreakBackground()
    }

    private func readCard() async throws {
        card = nil
        missingBlocks = []
        status = "Scanning…"
        try await model.client.setReaderMode(true)
        let tags = try await model.client.scanHF14A()
        guard let tag = tags.first else {
            status = "No tag found."
            return
        }
        uid = tag.uid.hex
        status = "Reading \(rejsekortReadPlan.count) blocks…"

        var blocks: [Int: String] = [:]
        var missing: [String] = []
        for (sector, block) in rejsekortReadPlan {
            let absBlock = sector < 32 ? sector * 4 + block : 32 * 4 + (sector - 32) * 16 + block
            do {
                let data = try await model.client.mf1ReadOneBlock(block: UInt8(absBlock), type: .a, key: rejsekortKeyForSector(sector))
                blocks[sector * 100 + block] = data.hex
            } catch {
                missing.append("S\(sector)B\(block)")
            }
        }
        missingBlocks = missing
        card = decodeRejsekort(blocks, uid: uid)
        status = "Done."
    }
}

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
            Section("DESFire — Reader-Mode Auth (real card on reader)") {
                Text("Reads a real DESFire card's key diversification response, ISO7816-4 wrapped. "
                     + "Only the firmware's own authenticate step runs — no AID database, brute force, or "
                     + "counterfeit mode: the firmware exposes no generic APDU/AID-enumeration command yet, "
                     + "so those parts of the Sailfish app's DESFire page aren't portable without new "
                     + "firmware-side support.")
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
