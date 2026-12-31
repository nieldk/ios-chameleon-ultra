import SwiftUI
import ChameleonKit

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
