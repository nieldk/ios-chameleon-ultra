import ChameleonKit
import SwiftUI

@main
struct ChameleonApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.ble)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @State private var tab = 0

    var body: some View {
        Group {
            if model.connected {
                TabView(selection: $tab) {
                    NavigationStack { DeviceView() }.tint(Phreak.green)
                        .tabItem { Label("Device", systemImage: "cpu") }.tag(0)
                    NavigationStack { SlotsView() }.tint(Phreak.violet)
                        .tabItem { Label("Slots", systemImage: "square.grid.2x2") }.tag(1)
                    NavigationStack { ScanView() }.tint(Phreak.cyan)
                        .tabItem { Label("HF", systemImage: "wave.3.right") }.tag(2)
                    NavigationStack { LFView() }.tint(Phreak.amber)
                        .tabItem { Label("LF", systemImage: "antenna.radiowaves.left.and.right") }.tag(3)
                    NavigationStack { EmulatorView() }.tint(Phreak.violet)
                        .tabItem { Label("Emulator", systemImage: "memorychip") }.tag(4)
                }
                .tint(Phreak.green)
            } else {
                NavigationStack { ConnectView() }
            }
        }
        #if DEBUG
        // CI screenshots: -demo YES -tab N
        .onAppear {
            guard UserDefaults.standard.bool(forKey: "demo"), !model.connected else { return }
            tab = UserDefaults.standard.integer(forKey: "tab")
            model.startDemo()
        }
        #endif
        .alert("Error", isPresented: Binding(get: { model.error != nil },
                                             set: { if !$0 { model.error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.error ?? "")
        }
    }
}

struct ConnectView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var ble: BLETransport

    var body: some View {
        List {
            Section(ble.state) {
                ForEach(ble.devices) { d in
                    Button(d.name.isEmpty ? d.id.uuidString : d.name) { ble.connect(d) }
                }
            }
            Button("Scan for devices") { ble.scan() }
            Button("Demo device") { model.startDemo() }
        }
        .navigationTitle("Chameleon Ultra")
    }
}

struct DeviceView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List {
            PhreakHeader(subtitle: "chameleon ultra control", tint: Phreak.green)
            Section { } header: { SectionLabel("Device", "cpu", Phreak.green) }
            LabeledContent("Name", value: model.name)
            LabeledContent("Model", value: model.info.model)
            LabeledContent("Firmware", value: model.info.version)
            LabeledContent("Git", value: model.info.git)
            LabeledContent("Chip ID", value: model.info.chipID)
            LabeledContent("Battery", value: "\(model.info.percent) % (\(model.info.millivolts) mV)")
            Section { } header: { SectionLabel("Tools", "wrench.and.screwdriver", Phreak.green) }
            NavigationLink { SettingsView() } label: { Label("Settings", systemImage: "gearshape") }
            NavigationLink { FirmwareUpdateView() } label: { Label("Firmware Update", systemImage: "bolt.fill").foregroundStyle(Phreak.amber) }
            NavigationLink { PebbleBridgeView(bridge: model.pebbleBridge) } label: { Label("Pebble Bridge", systemImage: "applewatch").foregroundStyle(Phreak.violet) }
            Button(role: .destructive) { model.disconnect() } label: { Label("Disconnect", systemImage: "xmark.circle") }
        }
        .navigationTitle("Device")
        .refreshable { model.run { try await model.refresh() } }
    }
}
