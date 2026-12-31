import SwiftUI

struct PebbleBridgeView: View {
    @ObservedObject var bridge: PebbleBridge

    var body: some View {
        Form {
            PhreakHeader(subtitle: "watch companion bridge", tint: Phreak.violet)
            Section {
                Toggle("Enabled", isOn: Binding(get: { bridge.enabled }, set: { bridge.enabled = $0 }))
                Text("Listens on 127.0.0.1:8765 for the Pebble watch app's companion JS (same protocol as the Sailfish version — install nieldk/pebble-ChameleonUltra on the watch).")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: { SectionLabel("Bridge", "applewatch", Phreak.violet) }
            Section {
                if bridge.paired { Label("A watch is paired.", systemImage: "checkmark.circle.fill").foregroundStyle(Phreak.green) }
                PrimaryActionButton(
                    title: bridge.pairSecondsLeft > 0 ? "Waiting… \(bridge.pairSecondsLeft)s" : "Pair New Watch (60s window)",
                    systemImage: "applewatch.radiowaves.left.and.right",
                    tint: Phreak.violet,
                    disabled: bridge.pairSecondsLeft > 0
                ) { bridge.pair() }
                Text("Open the watch app once this is tapped — the first token it sends within 60s is accepted.")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: { SectionLabel("Pairing", "person.badge.key", Phreak.violet) }
        }
        .navigationTitle("Pebble Bridge")
        .phreakBackground()
    }
}
