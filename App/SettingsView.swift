import ChameleonKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var old: DeviceSettings?
    @State private var new = DeviceSettings()
    @State private var name = ""
    @State private var trim = ""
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
                    Button("Save settings") {
                        guard let was = old else { return }
                        done {
                            try await model.client.apply(new, over: was)
                            try await load()
                        }
                    }
                    .disabled(new == old)
                }
            }
            Section("BLE name") {
                TextField("Name", text: $name).autocorrectionDisabled()
                Button("Save name") { done { try await model.client.setBleName(name) } }
            }
            Section("LF crystal trim (0.1 ppm)") {
                TextField("Trim", text: $trim).keyboardType(.numbersAndPunctuation)
                Button("Save trim") {
                    guard let v = Int16(trim) else {
                        model.error = "Trim must be -32768 to 32767"
                        return
                    }
                    done { try await model.client.setXtalTrim(v) }
                }
            }
            Section {
                Button("Delete BLE bonds", role: .destructive) { confirmBonds = true }
                Button("Reset settings", role: .destructive) { confirmReset = true }
                if !status.isEmpty { Text(status) }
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
