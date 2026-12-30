import ChameleonKit
import SwiftUI

struct ScanView: View {
    @EnvironmentObject var model: AppModel
    @State private var lines: [String] = []
    @State private var scanning = false

    var body: some View {
        List {
            Section {
                scan("HF 14A") {
                    try await model.client.scanHF14A().map {
                        "UID \($0.uid.hex)  ATQA \($0.atqa.hex)  SAK \(String(format: "%02X", $0.sak))"
                            + ($0.ats.isEmpty ? "" : "  ATS \($0.ats.hex)")
                    }
                }
                scan("EM410x") {
                    let t = try await model.client.scanEM410x()
                    return ["\(TagType.name(t.type))  ID \(t.id.hex)"]
                }
                scan("HID Prox") {
                    let h = try await model.client.scanHIDProx()
                    return ["Format \(h.format)  FC \(h.fc)  CN \(h.cn)"]
                }
                scan("Viking") {
                    let id = try await model.client.scanViking()
                    return ["ID \(id.hex)"]
                }
            }
            .disabled(scanning)
            Section("Result") {
                ForEach(lines, id: \.self) {
                    Text($0).font(.body.monospaced()).textSelection(.enabled)
                }
            }
        }
        .navigationTitle("Scan")
    }

    private func scan(_ title: String, _ op: @escaping @MainActor () async throws -> [String]) -> some View {
        Button(title) {
            scanning = true
            lines = []
            model.run {
                defer { scanning = false }
                lines = try await op()
            }
        }
    }
}
