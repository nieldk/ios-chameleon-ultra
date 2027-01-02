import SwiftUI
import ChameleonKit

/// JavaScript scripting against the connected device (JavaScriptCore). Mirrors
/// the Sailfish QJSEngine scripting page: cu.send/sleep/print/cmd/name.
struct ScriptView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var engine: ScriptEngine

    @State private var source =
        "// cu.send(cmd, hex, timeoutMs) -> { ok, status, data, error }\n" +
        "// cmd: an id, a 0x/decimal string, or a name ('GET_BATTERY_INFO').\n" +
        "var b = cu.send('GET_BATTERY_INFO')\n" +
        "if (b.ok) cu.print('battery: ' + b.data)\n" +
        "else cu.print('battery failed: ' + b.error)\n" +
        "cu.sleep(200)\n" +
        "var s = cu.send('HF14A_SCAN')\n" +
        "cu.print(s.ok ? ('scan: ' + s.data) : ('scan failed: ' + s.error))\n"

    var body: some View {
        Form {
            Section {
                Text("JavaScript runs against the connected device. cu.send(cmd, hex, timeoutMs) " +
                     "returns { ok, status, data, error }; cmd is an id, a 0x/decimal string, or an " +
                     "enum name. Also cu.sleep(ms), cu.print(text), cu.cmd(name), cu.name(id). Stop " +
                     "ends after the current cu.send/sleep; a pure-JS infinite loop can't be interrupted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Script") {
                TextEditor(text: $source)
                    .font(.system(.footnote, design: .monospaced))
                    .frame(minHeight: 190)
                    .disabled(engine.running)
                    .autocorrectionDisabled(true)
                    .textInputAutocapitalization(.never)
            }

            Section {
                PrimaryActionButton(title: engine.running ? "Running…" : "Run",
                                    systemImage: "play.fill", tint: Phreak.cyan,
                                    disabled: engine.running || !model.connected) {
                    engine.run(source)
                }
                if engine.running {
                    PrimaryActionButton(title: "Stop", systemImage: "stop.fill", tint: Phreak.red) {
                        engine.stop()
                    }
                }
            }

            if !engine.output.isEmpty {
                OutputLinesCard(title: "Output", tint: Phreak.cyan, lines: engine.output)
            }
        }
        .navigationTitle("Scripting")
        .phreakBackground()
    }
}
