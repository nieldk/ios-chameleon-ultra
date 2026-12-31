import SwiftUI
import ChameleonKit

/// Ports the Sailfish app's DebugLogPage: persistent flash-backed debug log
/// (level/status/read/clear), read-only bootloader-forwarding diagnostics
/// (BL_INFO, DFU versions), and a generic FDS flash-record dump — all
/// Phreakbyte-only, for diagnosing a device without SWD.
struct DebugLogView: View {
    @EnvironmentObject var model: AppModel
    @State private var st: LogStatus?
    @State private var logText = ""
    @State private var loading = false
    @State private var levelIndex = 0
    @State private var dfuApp: UInt32?
    @State private var dfuBootloader: UInt32?
    @State private var blInfoHex = ""
    @State private var fdsRecords: [FdsRecord] = []
    @State private var fdsDumpHex = ""
    @State private var fdsBusy = false

    static let levelNames = ["Off", "Error", "Warning", "Info", "Debug"]

    var body: some View {
        Form {
            Section("Status") {
                PrimaryActionButton(title: "Refresh", systemImage: "arrow.clockwise", tint: Phreak.cyan) {
                    model.run { st = try await model.client.logGetStatus() }
                }
                if let st {
                    Text("Level: \(Self.levelNames[Int(st.level)])").font(.footnote)
                    Text("Stored: \(st.stored) B in \(st.pages) page(s)").font(.footnote)
                    Text("Pending / dropped: \(st.pending) / \(st.dropped)").font(.footnote)
                    Text("Boots / errors: \(st.boots) / \(st.err)").font(.footnote)
                    if st.failed { Text("Flash log: FAILED").font(.footnote).foregroundStyle(Phreak.red) }
                }
                Picker("Log level", selection: $levelIndex) {
                    ForEach(Self.levelNames.indices, id: \.self) { Text(Self.levelNames[$0]).tag($0) }
                }
                .onChange(of: levelIndex) { new in
                    model.run {
                        try await model.client.logSetLevel(UInt8(new))
                        st = try await model.client.logGetStatus()
                    }
                }
                PrimaryActionButton(title: loading ? "Reading…" : "Read Log", systemImage: "doc.text", tint: Phreak.cyan, disabled: loading) {
                    loading = true
                    logText = ""
                    model.run {
                        defer { loading = false }
                        logText = try await model.client.logReadAll()
                    }
                }
                PrimaryActionButton(title: "Clear Device Log", systemImage: "trash", tint: Phreak.red) {
                    model.run {
                        try await model.client.logClear()
                        logText = ""
                        st = try await model.client.logGetStatus()
                    }
                }
            }
            if !logText.isEmpty {
                ScrollView { Text(logText).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 240)
            }
            Section("DFU / Bootloader (read-only)") {
                PrimaryActionButton(title: "Get DFU Versions", systemImage: "number", tint: Phreak.cyan) {
                    model.run {
                        let v = try await model.client.getDfuSettingsVersion()
                        dfuApp = v.app; dfuBootloader = v.bootloader
                    }
                }
                if let dfuApp { Text("App version: \(dfuApp)").font(.footnote) }
                if let dfuBootloader { Text("Bootloader version: \(dfuBootloader)").font(.footnote) }
                PrimaryActionButton(title: "Bootloader State (BL_INFO)", systemImage: "cpu", tint: Phreak.cyan) {
                    model.run { blInfoHex = try await model.client.blInfo().hex }
                }
                if !blInfoHex.isEmpty { Mono(blInfoHex) }
            }
            Section("Flash Records (FDS)") {
                PrimaryActionButton(title: "List Records", systemImage: "list.bullet", tint: Phreak.cyan) {
                    fdsDumpHex = ""
                    model.run { fdsRecords = try await model.client.fdsList() }
                }
                ForEach(fdsRecords) { rec in
                    Button {
                        fdsDumpHex = ""
                        fdsBusy = true
                        model.run {
                            defer { fdsBusy = false }
                            fdsDumpHex = try await model.client.fdsReadAll(rec).hex
                        }
                    } label: {
                        Text("file \(String(format: "%04X", rec.fileId))  key \(String(format: "%04X", rec.key))  \(rec.lengthBytes) B")
                            .font(.footnote.monospaced())
                    }
                }
                if fdsBusy { ProgressView() }
                if !fdsDumpHex.isEmpty { Mono(fdsDumpHex) }
            }
        }
        .navigationTitle("Debug Log")
        .phreakBackground()
        .task { model.run { st = try await model.client.logGetStatus(); levelIndex = Int(st?.level ?? 0) } }
    }
}
