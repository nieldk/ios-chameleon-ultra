import SwiftUI
import ChameleonKit

/// Generic standalone-mode control: covers GDB gateway, Logic analyser, DebugLog,
/// NFC canary, ESB, Zigbee, relay and every other hostless mode, since the firmware
/// exposes them all through the same CMD 7000-series surface rather than per-mode commands.
struct AdvancedView: View {
    @EnvironmentObject var model: AppModel
    @State private var available: [Bool] = []
    @State private var current: StandaloneModeState?
    @State private var status: [(String, String)] = []
    @State private var resultHex = ""
    @State private var optedIn = false

    var modes: [StandaloneMode] {
        guard !available.isEmpty else { return StandaloneMode.allCases }
        return StandaloneMode.allCases.filter { m in
            let i = Int(m.rawValue)
            return i >= available.count || available[i]
        }
    }

    var body: some View {
        Form {
            PhreakHeader(subtitle: "standalone modes", tint: Phreak.red)
            Section {
                if let current {
                    Text(current.mode.displayName)
                    if let fds = current.fds {
                        Text("FDS: \(fds.pagesAvailable) pages free, \(fds.validRecords) records")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Button("Refresh") { model.run { current = try await model.client.standaloneGetMode() } }
            } header: { SectionLabel("Current Mode", "cpu", Phreak.red) }
            Section {
                Toggle("I understand destructive modes (auto-clone / read-replay)", isOn: $optedIn)
                ForEach(modes, id: \.self) { m in
                    Button(m.displayName) {
                        model.run { current = try await model.client.standaloneSetMode(m, hostOptedIn: optedIn) }
                    }
                }
            } header: { SectionLabel("Select Mode", "list.bullet", Phreak.red) }
            Section {
                Button("Trigger (arm + fire)") { model.run { try await model.client.standaloneTrigger() } }
                Button("Disarm") { model.run { try await model.client.standaloneDisarm() } }
                Button("Status") { model.run { status = try await model.client.standaloneGetStatus() } }
                ForEach(status, id: \.0) { k, v in
                    HStack { Text(k).foregroundStyle(.secondary); Spacer(); Text(v) }.font(.footnote)
                }
            } header: { SectionLabel("Control", "playpause.fill", Phreak.red) }
            Section {
                Button("Drain result") { model.run { resultHex = try await model.client.standaloneDrainResult().hex } }
                Button("Clear result", role: .destructive) { model.run { try await model.client.standaloneClearResult() } }
                if !resultHex.isEmpty { Mono(resultHex) }
            } header: { SectionLabel("Result Buffer", "tray.full", Phreak.red) }
        }
        .navigationTitle("Advanced / Standalone")
        .phreakBackground()
        .task { try? await load() }
    }

    func load() async throws {
        available = try await model.client.standaloneGetAvailable()
        current = try await model.client.standaloneGetMode()
    }
}
