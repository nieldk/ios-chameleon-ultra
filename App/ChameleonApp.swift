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
                // The app paints its own dark background everywhere (Phreak.bg/
                // .card via .phreakBackground()), but never told SwiftUI the
                // color scheme is dark. On a device still in Light Mode, system
                // chrome -- navigation titles, bar-button text, alerts -- kept
                // rendering with light-mode (dark) text/foreground colors on
                // top of that dark background, i.e. dark text on a dark
                // background: unreadable on every screen, not just Connect.
                .preferredColorScheme(.dark)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @State private var tab = 0

    var body: some View {
        Group {
            if model.connected || model.dfuInProgress {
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
            PhreakHeader(subtitle: "connect a device", tint: Phreak.green)
            Section(ble.state) {
                ForEach(ble.devices) { d in
                    // Plain Button, not PrimaryActionButton: this is a
                    // dynamic list of found devices, not a single fixed
                    // action, so it keeps the row/disclosure shape -- but it
                    // still needs its own listRowBackground, since that
                    // doesn't reliably cascade from the List root to a
                    // Section's rows otherwise (the exact bug that left the
                    // two buttons below rendering with the system's plain
                    // white/green style instead of the app's).
                    Button(d.name.isEmpty ? d.id.uuidString : d.name) { ble.connect(d) }
                        .listRowBackground(Phreak.card)
                }
            }
            Section {
                PrimaryActionButton(title: "Scan for Devices", systemImage: "antenna.radiowaves.left.and.right", tint: Phreak.cyan) {
                    ble.scan()
                }
                PrimaryActionButton(title: "Demo Device", systemImage: "sparkles", tint: Phreak.violet) {
                    model.startDemo()
                }
            }
        }
        .navigationTitle("Chameleon Ultra")
        .phreakBackground()
    }
}

struct DeviceView: View {
    @EnvironmentObject var model: AppModel
    private let columns = [GridItem(.flexible()), GridItem(.flexible())]
    @State private var heap = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PhreakHeader(subtitle: "chameleon ultra control", tint: Phreak.green)

                CardSurface {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(model.name).font(.title3.weight(.bold))
                            Spacer()
                            Label("\(model.info.percent) %", systemImage: "battery.100")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Phreak.green)
                        }
                        infoRow("Model", model.info.model)
                        infoRow("Firmware", model.info.version)
                        infoRow("Git", model.info.git)
                        infoRow("Chip ID", model.info.chipID)
                        infoRow("Battery", "\(model.info.percent) % (\(model.info.millivolts) mV)")
                        if heap.isEmpty {
                            Button("Check Heap") {
                                model.run {
                                    let h = try await model.client.freeMemory()
                                    heap = "\(h.free / 1024) KB free / \(h.total / 1024) KB total"
                                }
                            }.font(.caption)
                        } else {
                            infoRow("Heap", heap)
                        }
                    }
                }

                Text("Tools").font(.headline).foregroundStyle(.secondary)
                LazyVGrid(columns: columns, spacing: 14) {
                    NavigationLink { SettingsView() } label: {
                        GridTileLabel(title: "Settings", systemImage: "gearshape", tint: Phreak.green)
                    }
                    NavigationLink { FirmwareUpdateView() } label: {
                        GridTileLabel(title: "Firmware Update", systemImage: "bolt.fill", tint: Phreak.amber)
                    }
                    NavigationLink { PebbleBridgeView(bridge: model.pebbleBridge) } label: {
                        GridTileLabel(title: "Pebble Bridge", systemImage: "applewatch", tint: Phreak.violet)
                    }
                    NavigationLink { DebugLogView() } label: {
                        GridTileLabel(title: "Debug Log", systemImage: "terminal", tint: Phreak.cyan)
                    }
                    NavigationLink { LogicAnalyzerView() } label: {
                        GridTileLabel(title: "Logic Analyser", systemImage: "waveform.path", tint: Phreak.violet)
                    }
                    NavigationLink { GdbGatewayView(session: model.gdbSession) } label: {
                        GridTileLabel(title: "GDB Gateway", systemImage: "ladybug", tint: Phreak.violet)
                    }
                    NavigationLink { ScriptView(engine: model.scriptEngine) } label: {
                        GridTileLabel(title: "Scripting", systemImage: "curlybraces", tint: Phreak.cyan)
                    }
                    GridTile(title: "Disconnect", systemImage: "xmark.circle", tint: Phreak.red) {
                        model.disconnect()
                    }
                }
            }
            .padding(16)
        }
        .navigationTitle("Device")
        .background(Phreak.bg)
        .refreshable { model.run { try await model.refresh() } }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Mono(value)
        }
        .font(.subheadline)
    }
}
