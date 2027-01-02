import SwiftUI

/// About screen — content ported from the Sailfish app's AboutPage.qml
/// (description/links/author/donate/license). The Sailfish page also has a
/// tap-the-logo-7-times Rejsekort easter egg; that's cosmetic rather than
/// functional, so it's left out here.
struct AboutView: View {
    private var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let sha = Bundle.main.infoDictionary?["GitCommitSHA"] as? String ?? "?"
        // b/sha come from CI (run number / git SHA) so two installs are never
        // mistaken for the same build -- local Xcode builds show "0/local".
        return "\(v) (build \(b) \u{00B7} \(sha))"
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 4) {
                    Text("ChameleonUltra").font(.title2.bold()).foregroundStyle(Phreak.cyan)
                    Text("v\(version)").font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            Section("Description") {
                Text("A native iOS companion app for the ChameleonUltra RFID/NFC multi-tool, built on the "
                     + "Phreakbyte fork. Supports HF (13.56 MHz) and LF (125 kHz) operations including tag "
                     + "scanning, emulation, MIFARE Classic attacks and key recovery, HF/LF sniffing, T55xx "
                     + "cloning, and ISO 14443-4 EMV contactless card emulation.")
                    .font(.footnote)
            }
            Section("Links") {
                Link(destination: URL(string: "https://github.com/nieldk/ios-chameleon-ultra")!) {
                    Label("github.com/nieldk/ios-chameleon-ultra", systemImage: "chevron.left.slash.chevron.right")
                }
                Link(destination: URL(string: "https://sec1.dk")!) {
                    Label("Blog — sec1.dk", systemImage: "newspaper")
                }
            }
            Section("Author") {
                Text("Niel Nielsen").font(.subheadline.bold())
                Link("github.com/NielDK", destination: URL(string: "https://github.com/NielDK")!)
            }
            Section("Support Development") {
                Link(destination: URL(string: "https://paypal.me/nieldk")!) {
                    HStack {
                        Circle().fill(Color(red: 0, green: 0x9c/255, blue: 0xde/255)).frame(width: 32, height: 32)
                            .overlay(Text("P").font(.headline.bold()).foregroundStyle(.white))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Support via PayPal").font(.subheadline.bold())
                            Text("paypal.me/nieldk").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("License") {
                Text("MIT License\n\nPermission is hereby granted, free of charge, to any person obtaining a copy "
                     + "of this software and associated documentation files, to deal in the Software without "
                     + "restriction, including without limitation the rights to use, copy, modify, merge, publish, "
                     + "distribute, sublicense, and/or sell copies of the Software, subject to the following "
                     + "conditions: the above copyright notice and this permission notice shall be included in "
                     + "all copies or substantial portions of the Software.\n\n"
                     + "THE SOFTWARE IS PROVIDED AS IS, WITHOUT WARRANTY OF ANY KIND.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("About")
        .phreakBackground()
    }
}
