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
            Section("Result") {
                ForEach(lines, id: \.self) { Mono($0) }
            }
        }
        .navigationTitle("HF")
    }
}
