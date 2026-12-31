import SwiftUI
import ChameleonKit

/// ICAO 9303 ePassport / eID reading over ISO14443-B/T=CL, via the device's
/// reader-mode PACE/BAC/secure-messaging commands. Matches the firmware
/// CLI's `hf emrtd info`: an unauthenticated probe first (does the chip
/// offer PACE at all), then PACE (full data-group walk, hash-checked
/// against EF.SOD) or BAC (session-keys only, no file reads -- the CLI
/// reference doesn't implement BAC secure messaging either) depending on
/// what's offered and what credentials are given.
struct PassportView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var reader = EmrtdReader()

    @State private var mrzLine2 = ""
    @State private var docNumber = ""
    @State private var birth = ""
    @State private var expiry = ""
    @State private var can = ""
    @State private var fast = false

    var body: some View {
        Form {
            PhreakHeader(subtitle: "ICAO 9303 · PACE / BAC", tint: Phreak.cyan)

            Section {
                HexField(title: "MRZ line 2 (44 chars, TD3)", text: $mrzLine2)
                Text("Or give the three fields separately:").font(.caption).foregroundStyle(.secondary)
                HexField(title: "Document number", text: $docNumber)
                HexField(title: "Date of birth (YYMMDD)", text: $birth)
                HexField(title: "Date of expiry (YYMMDD)", text: $expiry)
                HexField(title: "CAN (PACE only, 6 digits)", text: $can)
                Toggle("Fast (skip DG2/5/7 images)", isOn: $fast)
            } header: { SectionLabel("Credentials", "key.fill", Phreak.cyan) }

            Section {
                if reader.running {
                    PrimaryActionButton(title: "Cancel", systemImage: "xmark.circle", tint: Phreak.red) {
                        reader.cancel()
                    }
                } else {
                    PrimaryActionButton(title: "Read Passport", systemImage: "person.text.rectangle", tint: Phreak.cyan) {
                        Task {
                            var input = EmrtdInput()
                            input.mrzLine2 = mrzLine2; input.docNumber = docNumber
                            input.birth = birth; input.expiry = expiry; input.can = can
                            input.fast = fast
                            await reader.read(model.client, input)
                        }
                    }
                }
                if !reader.status.isEmpty { Text(reader.status).font(.footnote).foregroundStyle(.secondary) }
                if !reader.error.isEmpty { Text(reader.error).font(.footnote).foregroundStyle(Phreak.red) }
            }

            ForEach(reader.sections) { section in
                Section {
                    if let imageData = section.image, let ui = UIImage(data: imageData) {
                        Image(uiImage: ui).resizable().scaledToFit()
                            .frame(maxHeight: 220).clipShape(RoundedRectangle(cornerRadius: 10))
                            .listRowBackground(Phreak.card)
                    }
                    ForEach(section.rows) { r in
                        LabeledContent(r.label, value: r.value)
                            .font(.system(.footnote, design: .monospaced))
                    }
                } header: { SectionLabel(section.title, "doc.text.magnifyingglass", Phreak.violet) }
            }
        }
        .navigationTitle("Passport (ICAO 9303)")
        .phreakBackground()
        .onDisappear { reader.discard() }
    }
}
