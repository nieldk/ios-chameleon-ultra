import SwiftUI
import ChameleonKit

/// Reading/writing a real MIFARE Ultralight C / NTAG tag over the air (password-authed variants).
struct MfuNtagView: View {
    @EnvironmentObject var model: AppModel
    @State private var keyHex = String(repeating: "00", count: 16)
    @State private var page = "04"
    @State private var count = "1"
    @State private var writeHex = "00000000"
    @State private var output = ""
    @State private var authed = false

    var body: some View {
        Form {
            Section("Ultralight-C 3DES key (16 bytes hex)") {
                HexField(title: "Key", text: $keyHex)
                PrimaryActionButton(title: "Authenticate", systemImage: "key.fill", tint: Phreak.cyan) {
                    model.run {
                        guard let k = model.bytes(keyHex, 16) else { return }
                        authed = try await model.client.mf0UlcAuth(key16: k)
                        output = authed ? "auth OK" : "auth failed"
                    }
                }
                Text(authed ? "Authenticated" : "Not authenticated").font(.footnote).foregroundStyle(.secondary)
            }
            Section("Read pages") {
                HexField(title: "Start page", text: $page)
                HexField(title: "Count", text: $count)
                PrimaryActionButton(title: "Read", systemImage: "doc.text.magnifyingglass", tint: Phreak.cyan) {
                    model.run {
                        guard let k = model.bytes(keyHex, 16), let p = model.bytes(page, 1), let c = model.bytes(count, 1) else { return }
                        output = try await model.client.mf0UlcRead(key16: k, page: p[0], count: c[0]).hex
                    }
                }
            }
            Section("Write one page (4 bytes hex)") {
                HexField(title: "Data", text: $writeHex)
                PrimaryActionButton(title: "Write", systemImage: "square.and.arrow.down", tint: Phreak.cyan) {
                    model.run {
                        guard let k = model.bytes(keyHex, 16), let p = model.bytes(page, 1), let d = model.bytes(writeHex, 4) else { return }
                        try await model.client.mf0UlcWrite(key16: k, page: p[0], page4: d)
                        output = "wrote page \(p[0])"
                    }
                }
            }
            if !output.isEmpty { OutputCard(tint: Phreak.cyan, text: output) }
        }
        .navigationTitle("MFU/NTAG (password)")
        .phreakBackground()
    }
}
