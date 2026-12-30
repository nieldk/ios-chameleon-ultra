import ChameleonKit
import SwiftUI

struct ScanView: View {
    @EnvironmentObject var model: AppModel
    @State private var lines: [String] = []
    @State private var scanning = false

    var body: some View {
        List {
            Button("Scan HF 14A") {
                scanning = true
                lines = []
                model.run {
                    defer { scanning = false }
                    lines = try await model.client.scanHF14A().map {
                        "UID \($0.uid.hex)  ATQA \($0.atqa.hex)  SAK \(String(format: "%02X", $0.sak))"
                            + ($0.ats.isEmpty ? "" : "  ATS \($0.ats.hex)")
                    }
                }
            }
            .disabled(scanning)
            Button("Scan HF 14B") {
                model.run {
                    let (atqb, attrib) = try await model.client.hf14bScan()
                    lines = ["14B ATQB \(atqb.hex)" + (attrib.map { "  Attrib \(String(format: "%02X", $0))" } ?? "")]
                }
            }
            Section("Result") {
                ForEach(lines, id: \.self) { Mono($0) }
            }
            Section("Attacks & raw access") {
                NavigationLink("MFC Attacks (keys, darkside, dump)") { HfAttacksView() }
                NavigationLink("Raw 14A / Sniff") { Hf14ARawView() }
                NavigationLink("Static Response (HF14A-4 / EMV)") { Hf14a4View() }
                NavigationLink("MFU/NTAG (password-authed)") { MfuNtagView() }
                NavigationLink("HF Extras (14B/ST25TA/ST25TB/DESFire)") { HfExtrasView() }
                NavigationLink("Passport (ICAO 9303)") { PassportView() }
                NavigationLink("Rejsekort") { RejsekortView() }
                NavigationLink("Advanced / Standalone (GDB, Logic, DebugLog, …)") { AdvancedView() }
            }
        }
        .navigationTitle("HF")
    }
}
