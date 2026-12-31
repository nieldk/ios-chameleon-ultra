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
struct RejsekortView: View {
    @EnvironmentObject var model: AppModel
    @State private var output = ""
    // Calypso "1TIC.ICA" AID, used by Rejsekort and several other European transit systems.
    static let calypsoAID = Data([0x31, 0x54, 0x49, 0x43, 0x2E, 0x49, 0x43, 0x41])

    var body: some View {
        Form {
            Section("Card identification") {
                PrimaryActionButton(title: "Scan 14B + Select Calypso App", systemImage: "antenna.radiowaves.left.and.right", tint: Phreak.cyan) {
                    model.run {
                        let scan = try await model.client.hf14bScan()
                        let selectApdu = Data([0x00, 0xA4, 0x04, 0x00, UInt8(Self.calypsoAID.count)]) + Self.calypsoAID + Data([0x00])
                        let (_, responses) = try await model.client.hf14b4ReaderApdu([selectApdu])
                        output = "ATQB \(scan.atqb.hex)\nSELECT → \(responses.first?.hex ?? "(no response)")"
                    }
                }
            }
            Section("Raw APDU") {
                PrimaryActionButton(title: "Read EF_ID (Record 1)", systemImage: "doc.text", tint: Phreak.cyan) {
                    model.run {
                        let readApdu = Data([0x00, 0xB2, 0x01, 0x04, 0x00])
                        let (_, responses) = try await model.client.hf14b4ReaderApdu([readApdu])
                        output = responses.first?.hex ?? "(no response)"
                    }
                }
            }
            if !output.isEmpty { OutputCard(tint: Phreak.cyan, text: output) }
            Section {
                Text("Rejsekort's balance/trip-history fields are proprietary and encrypted with Danish-operator keys the device doesn't have — this reads only the public Calypso identification file.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Rejsekort")
        .phreakBackground()
    }
}

/// 14B family extras: ST25TB scan/emulation image, ST25TA (Type 4A) NDEF, DESFire reader + credential blob.
struct HfExtrasView: View {
    @EnvironmentObject var model: AppModel
    @State private var output = ""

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
            }
            if !output.isEmpty { OutputCard(tint: Phreak.cyan, text: output) }
        }
        .navigationTitle("HF Extras (14B/DESFire)")
        .phreakBackground()
    }
}
