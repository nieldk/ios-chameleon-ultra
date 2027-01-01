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
    @State private var resultData = Data()
    @State private var authSessions: [StandaloneAuthTraceSession] = []
    @State private var capabilities = ""
    @State private var crackedKeys: [UUID: Data] = [:]
    @State private var hfConfig = Client.Hf14aConfig()
    @State private var confirmWipe = false
    @State private var benchResult = ""
    @State private var configHex = ""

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
                Toggle("I understand destructive modes (auto-clone / read-replay / GDB gateway)", isOn: $optedIn)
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
                // Config blobs are mode-specific (StandalonePage.qml documents each
                // one's layout -- e.g. NFC Canary: [1, min_level, cooldown_s, flags];
                // Zigbee: [ver, channel/reserved, dwell u16 LE, ...]; ESB: [1, addr[5],
                // channel, bitrate, dwell u16 LE]; Spectrum: [1, start u16 LE, count,
                // repeat]). Rather than build 15 bespoke per-protocol forms, this is a
                // raw-hex editor against the SAME standaloneGetConfig/SetConfig calls
                // those forms would use -- every mode's config is reachable today,
                // just as bytes instead of named fields.
                HexField(title: "Config (hex) for \(selected.displayName)", text: $configHex)
                PrimaryActionButton(title: "Get Config", systemImage: "arrow.down.circle", tint: Phreak.cyan) {
                    model.run { configHex = try await model.client.standaloneGetConfig(selected).hex }
                }
                PrimaryActionButton(title: "Set Config", systemImage: "arrow.up.circle", tint: Phreak.cyan) {
                    model.run {
                        guard let d = Data(hex: configHex) else { model.error = "Bad hex"; return }
                        try await model.client.standaloneSetConfig(selected, d)
                    }
                }
            } header: { SectionLabel("Mode Config (raw hex)", "slider.horizontal.3", Phreak.cyan) }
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
                    model.run {
                        resultData = try await model.client.standaloneDrainResult()
                        resultHex = resultData.hex
                        // Auth trace / emulation trace both pack a sequence of
                        // [session][status][len][hf14aSniff-format frames] records --
                        // decode them when that's the mode currently selected.
                        authSessions = (selected == .authTrace || selected == .emulTrace)
                            ? parseStandaloneAuthTraceBuffer(resultData) : []
                    }
                }
                PrimaryActionButton(title: "Clear Result", systemImage: "trash", tint: Phreak.red) {
                    model.run { try await model.client.standaloneClearResult(); resultData = Data(); authSessions = [] }
                }
            } header: { SectionLabel("Result Buffer", "tray.full", Phreak.red) }
            if !resultHex.isEmpty { OutputCard(tint: Phreak.red, text: resultHex) }
            if !authSessions.isEmpty {
                Section {
                    ForEach(authSessions) { s in
                        let statusText = s.status == 0 ? "OK" : s.status == 1 ? "auth failed" : s.status == 3 ? "no tag" : "status \(s.status)"
                        let nonces = extractHf14aNonces(s.frames)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Session \(s.num): \(statusText), \(s.frames.count) frame(s)").font(.caption.weight(.semibold))
                            ForEach(nonces) { n in
                                Text(n.at.isEmpty ? "nt=\(n.nt) nr=\(n.nr) ar=\(n.ar)" : "mfkey64 \(n.uid) \(n.nt) \(n.nr) \(n.ar) \(n.at)")
                                    .font(.caption2.monospaced()).textSelection(.enabled)
                                if let key = crackedKeys[n.id] {
                                    Text("Key: \(key.hex)").font(.caption.weight(.bold)).foregroundStyle(Phreak.green)
                                } else if !n.at.isEmpty {
                                    Button("Crack on device") {
                                        if let uid = Data(hex: n.uid), let nt = Data(hex: n.nt), let nr = Data(hex: n.nr),
                                           let ar = Data(hex: n.ar), let at = Data(hex: n.at),
                                           let key = MfcCrypto.key64Recover(uid: uid, nt: nt, nr: nr, ar: ar, at: at) {
                                            crackedKeys[n.id] = key
                                        }
                                    }.font(.caption2).tint(Phreak.cyan)
                                }
                            }
                        }
                    }
                } header: { SectionLabel("Captured Sessions", "list.bullet.rectangle", Phreak.amber) }
            }
            Section {
                PrimaryActionButton(title: "Get Device Capabilities", systemImage: "list.bullet.clipboard", tint: Phreak.red) {
                    model.run { capabilities = decodeCapabilities(try await model.client.deviceCapabilities()) }
                }
                if !capabilities.isEmpty { OutputCard(tint: Phreak.red, text: capabilities) }
            } header: { SectionLabel("Capabilities", "cpu", Phreak.red) }

            Section {
                PrimaryActionButton(title: "Get HF14A Config", systemImage: "arrow.down.circle", tint: Phreak.cyan) {
                    model.run { hfConfig = try await model.client.hf14aGetConfig() }
                }
                Stepper("BCC override: \(hfConfig.bcc)", value: $hfConfig.bcc, in: -1...1)
                Stepper("CL2 override: \(hfConfig.cl2)", value: $hfConfig.cl2, in: -1...1)
                Stepper("CL3 override: \(hfConfig.cl3)", value: $hfConfig.cl3, in: -1...1)
                Stepper("RATS override: \(hfConfig.rats)", value: $hfConfig.rats, in: -1...1)
                PrimaryActionButton(title: "Set HF14A Config", systemImage: "arrow.up.circle", tint: Phreak.cyan) {
                    model.run { try await model.client.hf14aSetConfig(hfConfig) }
                }
            } header: { SectionLabel("HF14A Config (magic-card quirks)", "wand.and.rays", Phreak.cyan) }

            Section {
                Text("Measures bulk device-to-host throughput over the current link (BLE notifications or USB serial).")
                    .font(.footnote).foregroundStyle(.secondary)
                PrimaryActionButton(title: "Run Benchmark (32 KB)", systemImage: "speedometer", tint: Phreak.violet) {
                    benchResult = "Running…"
                    model.run {
                        let r = try await model.client.bleBench(bytes: 32 * 1024)
                        let kbps = r.elapsedMs > 0 ? (Double(r.totalBytes) / 1024.0) / (Double(r.elapsedMs) / 1000.0) : 0
                        benchResult = String(format: "%.1f KB in %d ms — %.1f KB/s", Double(r.totalBytes) / 1024.0, r.elapsedMs, kbps)
                    }
                }
                if !benchResult.isEmpty { Text(benchResult).font(.footnote).foregroundStyle(.secondary) }
            } header: { SectionLabel("BLE Link Benchmark", "gauge.with.dots.needle.67percent", Phreak.violet) }

            Section {
                Text("These actions are irreversible or potentially destructive.")
                    .font(.footnote).foregroundStyle(Phreak.red)
                PrimaryActionButton(title: "Wipe Flash Data Storage", systemImage: "trash.fill", tint: Phreak.red) {
                    confirmWipe = true
                }
            } header: { SectionLabel("Danger Zone", "exclamationmark.triangle.fill", Phreak.red) }
        }
        .navigationTitle("Advanced / Standalone")
        .phreakBackground()
        .task { try? await load() }
        .confirmationDialog("Wipe flash data storage? This erases every slot and setting.", isPresented: $confirmWipe, titleVisibility: .visible) {
            Button("Wipe", role: .destructive) { model.run { try await model.client.wipeFds() } }
        }
    }

    func load() async throws {
        available = try await model.client.standaloneGetAvailable()
        current = try await model.client.standaloneGetMode()
    }
}
