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
    // Tracks whether a flash attempt has actually been launched, so the
    // onDisappear safety net below can't fire mid-flight. `dfu.progress`
    // stays exactly 0 for the whole init-packet phase (progress is only
    // updated once the firmware *data* object starts sending -- see
    // DfuClient.sendObject), so "progress == 0" was a false signal for
    // "nothing started": if the transfer stalled or a disconnect was still
    // being surfaced during that phase and the user backed out, it looked
    // identical to never having started one at all.
    @State private var flashStarted = false

    var body: some View {
        Form {
            PhreakHeader(subtitle: "secure DFU over BLE", tint: Phreak.amber)
            progressHero
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            Section {
                Button("Read versions") {
                    model.run {
                        bootloaderVersion = try? await model.client.getBootloaderVersion()
                        appVersion = try? await model.client.getDfuAppVersion()
                    }
                }
                if let v = bootloaderVersion { Text("Bootloader: \(v)") }
                if let v = appVersion { Text("App version counter: \(v)") }
            } header: { SectionLabel("Current Firmware", "info.circle", Phreak.amber) }
            Section {
                Text("The device reboots into its Nordic Secure DFU bootloader and disconnects from this app — that's expected.")
                    .font(.footnote).foregroundStyle(.secondary)
                PrimaryActionButton(title: "Enter Bootloader", systemImage: "arrow.triangle.2.circlepath", tint: Phreak.amber) {
                    // The device disconnects as soon as it reboots into the
                    // bootloader -- that's expected, not a dropped link, so
                    // keep the app on this screen instead of snapping back
                    // to the connect screen (see AppModel.dfuInProgress).
                    model.dfuInProgress = true
                    model.client.enterBootloader()
                }
            } header: { SectionLabel("1. Enter DFU Mode", "arrow.triangle.2.circlepath", Phreak.amber) }
            Section {
                Text("Pick the .zip DFU package produced by the firmware's build.sh (manifest.json + .dat + .bin).")
                    .font(.footnote).foregroundStyle(.secondary)
                PrimaryActionButton(title: "Choose Package and Flash…", systemImage: "square.and.arrow.down", tint: Phreak.amber) {
                    picking = true
                }
            } header: { SectionLabel("2. Flash a Firmware Package", "square.and.arrow.down", Phreak.amber) }
        }
        .navigationTitle("Firmware Update")
        .phreakBackground()
        .onDisappear {
            // Safety net for "entered the bootloader, then backed out
            // without ever picking a package": don't leave the app
            // permanently believing a DFU flash is in flight. Gated on
            // flashStarted rather than dfu.progress == 0 -- once a flash
            // attempt is actually running, only its own completion (success
            // or a thrown error, both below) may clear dfuInProgress. Letting
            // this heuristic clear it mid-flight -- while the device may
            // still be sitting disconnected in the bootloader -- is what
            // previously kicked the whole connected-or-dfuInProgress view
            // back to its root the moment the user backed out of a stalled
            // update, rather than leaving them able to return here and retry.
            if !flashStarted { model.dfuInProgress = false }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.zip]) { result in
            switch result {
            case .success(let url):
                error = nil
                flashStarted = true
                Task {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    defer { model.dfuInProgress = false }
                    do { try await dfu.run(packageURL: url) }
                    catch { self.error = error.localizedDescription }
                }
            case .failure(let e):
                error = e.localizedDescription
            }
        }
    }

    private var progressHero: some View {
        CardSurface {
            VStack(spacing: 10) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(Phreak.amber)
                Text(dfu.status)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                ProgressView(value: dfu.progress)
                    .tint(Phreak.amber)
                if let error {
                    Text(error).font(.caption).foregroundStyle(Phreak.red)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }
}
