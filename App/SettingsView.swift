import ChameleonKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var old: DeviceSettings?
    @State private var new = DeviceSettings()
    @State private var name = ""
    @State private var trim = ""
    @State private var measuring = false
    @State private var measureStatus = ""
    @State private var confirmReset = false
    @State private var confirmBonds = false
    @State private var status = ""

    var body: some View {
        Form {
            PhreakHeader(subtitle: "device settings", tint: Phreak.green)
            if old != nil {
                Section("Buttons") {
                    button("A short", $new.buttonA)
                    button("B short", $new.buttonB)
                    button("A long", $new.longA)
                    button("B long", $new.longB)
                }
                Section("Device") {
                    Picker("Animation", selection: $new.animationMode) {
                        Text("Full").tag(UInt8(0))
                        Text("Minimal").tag(UInt8(1))
                        Text("None").tag(UInt8(2))
                        Text("Symmetric").tag(UInt8(3))
                    }
                    Stepper("Sleep after \(new.sleepTimeout) s", value: $new.sleepTimeout)
                    Toggle("BLE pairing", isOn: $new.pairing)
                    TextField("Pairing key (6 digits)", text: $new.pairingKey).keyboardType(.numberPad)
                    PrimaryActionButton(title: "Save Settings", systemImage: "checkmark.circle", tint: Phreak.green, disabled: new == old) {
                        guard let was = old else { return }
                        done {
                            try await model.client.apply(new, over: was)
                            try await load()
                        }
                    }
                }
            }
            Section("BLE name") {
                TextField("Name", text: $name).autocorrectionDisabled()
                PrimaryActionButton(title: "Save Name", systemImage: "checkmark.circle", tint: Phreak.green) {
                    done { try await model.client.setBleName(name) }
                }
            }
            Section("LF crystal trim (0.1 ppm)") {
                TextField("Trim", text: $trim).keyboardType(.numbersAndPunctuation)
                PrimaryActionButton(title: "Save Trim", systemImage: "checkmark.circle", tint: Phreak.green) {
                    guard let v = Int16(trim) else {
                        model.error = "Trim must be -32768 to 32767"
                        return
                    }
                    done { try await model.client.setXtalTrim(v) }
                }
                if !measuring {
                    PrimaryActionButton(title: "Measure Live Ticks", systemImage: "waveform.path.ecg", tint: Phreak.cyan) {
                        measuring = true
                        done {
                            try await model.client.xtalStart()
                            measureStatus = "Measuring… tap Read while armed"
                        }
                    }
                } else {
                    PrimaryActionButton(title: "Read Ticks", systemImage: "arrow.clockwise", tint: Phreak.cyan) {
                        done {
                            let r = try await model.client.xtalReadTicks()
                            measureStatus = "\(r.ticks) ticks" + (r.lapsed ? " (window elapsed)" : "") + (r.running ? "" : " — stopped")
                            if !r.running { measuring = false }
                        }
                    }
                    PrimaryActionButton(title: "Stop", systemImage: "stop.circle", tint: Phreak.red) {
                        done {
                            let r = try await model.client.xtalStop()
                            measureStatus = "Final: \(r.ticks) ticks" + (r.lapsed ? " (window elapsed)" : "")
                            measuring = false
                        }
                    }
                }
                if !measureStatus.isEmpty { Text(measureStatus).font(.footnote).foregroundStyle(.secondary) }
            }
            Section {
                PrimaryActionButton(title: "Delete BLE Bonds", systemImage: "trash", tint: Phreak.red) { confirmBonds = true }
                PrimaryActionButton(title: "Reset Settings", systemImage: "arrow.counterclockwise", tint: Phreak.red) { confirmReset = true }
                if !status.isEmpty { Text(status) }
            }
            Section {
                NavigationLink { AboutView() } label: { Label("About", systemImage: "info.circle") }
            }
        }
        .navigationTitle("Settings")
        .phreakBackground()
        .task {
            model.run { try await load() }
            // Phreakbyte only, ignored on other firmware
            name = (try? await model.client.bleName()) ?? ""
            trim = (try? await model.client.xtalTrim()).map(String.init) ?? ""
        }
        .confirmationDialog("Delete all BLE bonds?", isPresented: $confirmBonds, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { done { try await model.client.deleteBonds() } }
        }
        .confirmationDialog("Reset all settings?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) {
                done {
                    try await model.client.resetSettings()
                    try await load()
                }
            }
        }
    }

    private func button(_ title: String, _ value: Binding<UInt8>) -> some View {
        Picker(title, selection: value) {
            ForEach(DeviceSettings.buttonFunctions.indices, id: \.self) {
                Text(DeviceSettings.buttonFunctions[$0]).tag(UInt8($0))
            }
        }
    }

    private func load() async throws {
        let s = try await model.client.settings()
        old = s
        new = s
    }

    private func done(_ op: @escaping @MainActor () async throws -> Void) {
        status = ""
        model.run {
            try await op()
            status = "Done"
        }
    }
}
