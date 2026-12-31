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
    @State private var selected: StandaloneMode = .disabled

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
                PrimaryActionButton(title: "Refresh", systemImage: "arrow.clockwise", tint: Phreak.red) {
                    model.run { current = try await model.client.standaloneGetMode() }
                }
            } header: { SectionLabel("Current Mode", "cpu", Phreak.red) }
            Section {
                Toggle("I understand destructive modes (auto-clone / read-replay)", isOn: $optedIn)
                // 23 modes don't fit as individual buttons without turning the screen into a
                // wall of pills, so this is a picker (scan the names) + one primary action.
                Picker("Mode", selection: $selected) {
                    ForEach(modes, id: \.self) { Text($0.displayName).tag($0) }
                }
                PrimaryActionButton(title: "Set Mode", systemImage: "checkmark.circle", tint: Phreak.red) {
                    model.run { current = try await model.client.standaloneSetMode(selected, hostOptedIn: optedIn) }
                }
            } header: { SectionLabel("Select Mode", "list.bullet", Phreak.red) }
            Section {
                PrimaryActionButton(title: "Trigger (arm + fire)", systemImage: "bolt.fill", tint: Phreak.red) {
                    model.run { try await model.client.standaloneTrigger() }
                }
                PrimaryActionButton(title: "Disarm", systemImage: "xmark.shield", tint: Phreak.red) {
                    model.run { try await model.client.standaloneDisarm() }
                }
                PrimaryActionButton(title: "Status", systemImage: "info.circle", tint: Phreak.red) {
                    model.run { status = try await model.client.standaloneGetStatus() }
                }
                ForEach(status, id: \.0) { k, v in
                    HStack { Text(k).foregroundStyle(.secondary); Spacer(); Text(v) }.font(.footnote)
                }
            } header: { SectionLabel("Control", "playpause.fill", Phreak.red) }
            Section {
                PrimaryActionButton(title: "Drain Result", systemImage: "tray.and.arrow.down", tint: Phreak.red) {
                    model.run { resultHex = try await model.client.standaloneDrainResult().hex }
                }
                PrimaryActionButton(title: "Clear Result", systemImage: "trash", tint: Phreak.red) {
                    model.run { try await model.client.standaloneClearResult() }
                }
            } header: { SectionLabel("Result Buffer", "tray.full", Phreak.red) }
            if !resultHex.isEmpty { OutputCard(tint: Phreak.red, text: resultHex) }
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
