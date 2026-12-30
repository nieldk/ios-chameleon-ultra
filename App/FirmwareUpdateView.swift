import SwiftUI
import UniformTypeIdentifiers
import ChameleonKit

struct FirmwareUpdateView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var dfu = DfuClient()
    @State private var picking = false
    @State private var bootloaderVersion: UInt32?
    @State private var appVersion: UInt32?
    @State private var error: String?

    var body: some View {
        Form {
            Section("Current firmware") {
                Button("Read versions") {
                    model.run {
                        bootloaderVersion = try? await model.client.getBootloaderVersion()
                        appVersion = try? await model.client.getDfuAppVersion()
                    }
                }
                if let v = bootloaderVersion { Text("Bootloader: \(v)") }
                if let v = appVersion { Text("App version counter: \(v)") }
            }
            Section("1. Enter DFU mode") {
                Text("The device reboots into its Nordic Secure DFU bootloader and disconnects from this app — that's expected.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Enter bootloader") { model.client.enterBootloader() }
            }
            Section("2. Flash a firmware package") {
                Text("Pick the .zip DFU package produced by the firmware's build.sh (manifest.json + .dat + .bin).")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Choose package and flash…") { picking = true }
                ProgressView(value: dfu.progress)
                Text(dfu.status).font(.footnote).foregroundStyle(.secondary)
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Firmware Update")
        .fileImporter(isPresented: $picking, allowedContentTypes: [.zip]) { result in
            switch result {
            case .success(let url):
                error = nil
                Task {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    do { try await dfu.run(packageURL: url) }
                    catch { self.error = error.localizedDescription }
                }
            case .failure(let e):
                error = e.localizedDescription
            }
        }
    }
}
