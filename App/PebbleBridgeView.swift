import SwiftUI

struct PebbleBridgeView: View {
    @ObservedObject var bridge: PebbleBridge

    var body: some View {
        Form {
            Section("Bridge") {
                Toggle("Enabled", isOn: Binding(get: { bridge.enabled }, set: { bridge.enabled = $0 }))
                Text("Listens on 127.0.0.1:8765 for the Pebble watch app's companion JS (same protocol as the Sailfish version — install nieldk/pebble-ChameleonUltra on the watch).")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Pairing") {
                if bridge.paired { Text("A watch is paired.") }
                Button(bridge.pairSecondsLeft > 0 ? "Waiting… \(bridge.pairSecondsLeft)s" : "Pair new watch (60s window)") {
                    bridge.pair()
                }
                Text("Open the watch app once this is tapped — the first token it sends within 60s is accepted.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Pebble Bridge")
    }
}
