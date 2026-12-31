import SwiftUI
import ChameleonKit
import UniformTypeIdentifiers

/// Ports AdvancedPage.qml's HF trace tooling: frame-level ISO14443A/ISO7816
/// decode of a sniff or auth-trace capture, PM3 binary trace save/load, and
/// MIFARE Classic auth-nonce extraction for mfkey64. The raw hf14aSniff
/// button already exists in AttackViews' "Raw 14A / Sniff" screen (hex dump
/// only) -- this screen is the decoding/analysis layer on top of captures,
/// plus the new reader-mode "HF Auth Trace" (cmd 2017) which has no raw-hex
/// equivalent anywhere else in the app.
struct Hf14aTraceView: View {
    @EnvironmentObject var model: AppModel

    @State private var frames: [Hf14aFrame] = []
    @State private var nonces: [Hf14aNonce] = []
    @State private var crackedKeys: [UUID: Data] = [:]
    @State private var status = "No capture yet."

    @State private var blockText = "4"
    @State private var keyType: MfcKeyType = .a
    @State private var keyHex = "FFFFFFFFFFFF"
    @State private var timeoutMs = 5000

    @State private var traceDoc = TraceFileDocument(data: Data())
    @State private var showExporter = false
    @State private var showImporter = false

    var body: some View {
        Form {
            PhreakHeader(subtitle: "frame decode & mfkey", tint: Phreak.cyan)

            Section {
                PrimaryActionButton(title: "Sniff HF14A (5s)", systemImage: "waveform", tint: Phreak.cyan) {
                    model.run {
                        status = "Sniffing…"
                        let buf = try await model.client.hf14aSniff(timeoutMs: 5000)
                        apply(buf, label: "sniff")
                    }
                }
            } header: { SectionLabel("Passive Sniff", "dot.radiowaves.left.and.right", Phreak.cyan) }

            Section {
                HexField(title: "Block", text: $blockText)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                Picker("Key type", selection: $keyType) {
                    Text("A").tag(MfcKeyType.a)
                    Text("B").tag(MfcKeyType.b)
                }.pickerStyle(.segmented)
                HexField(title: "Key (6 bytes hex)", text: $keyHex)
                Stepper("Timeout: \(timeoutMs) ms", value: $timeoutMs, in: 500...30000, step: 500)
                PrimaryActionButton(title: "Capture Auth Trace", systemImage: "key.radiowaves.forward", tint: Phreak.violet) {
                    model.run {
                        guard let block = UInt8(blockText) else { model.error = "Block must be 0-255"; return }
                        guard let key = model.bytes(keyHex, 6) else { return }
                        status = "Polling for a card…"
                        let (st, buf) = try await model.client.hf14aAuthTrace(block: block, keyType: keyType, key: key, timeoutMs: timeoutMs)
                        let label = st == Status.hfOK ? "auth OK" : st == Status.hfNoTag ? "no tag" : "auth failed (status 0x\(String(st, radix: 16)))"
                        apply(buf, label: label)
                    }
                }
            } header: { SectionLabel("HF Auth Trace (reader mode)", "antenna.radiowaves.left.and.right", Phreak.violet) }

            Section {
                Text(status).font(.footnote).foregroundStyle(.secondary)
                if !frames.isEmpty {
                    PrimaryActionButton(title: "Save as .trace (PM3 format)", systemImage: "square.and.arrow.down", tint: Phreak.cyan) {
                        traceDoc = TraceFileDocument(data: encodePm3Trace(frames))
                        showExporter = true
                    }
                }
                PrimaryActionButton(title: "Load .trace file", systemImage: "square.and.arrow.up", tint: Phreak.cyan) {
                    showImporter = true
                }
                PrimaryActionButton(title: "Clear", systemImage: "trash", tint: Phreak.red) {
                    frames = []; nonces = []; crackedKeys = [:]; status = "No capture yet."
                }
            } header: { SectionLabel("Trace File", "doc.badge.gearshape", Phreak.cyan) }

            if !nonces.isEmpty {
                Section {
                    ForEach(nonces) { n in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("UID \(n.uid)  block \(n.block) key\(n.keyType)").font(.caption.weight(.semibold))
                            if n.at.isEmpty {
                                Text("nt=\(n.nt) nr=\(n.nr) ar=\(n.ar)  (no at captured -- need a 2nd session for mfkey32v2)")
                                    .font(.caption2.monospaced()).foregroundStyle(.secondary)
                            } else {
                                Text("mfkey64 \(n.uid) \(n.nt) \(n.nr) \(n.ar) \(n.at)")
                                    .font(.caption2.monospaced()).textSelection(.enabled)
                                if let key = crackedKeys[n.id] {
                                    Text("Key: \(key.hex)").font(.caption.weight(.bold)).foregroundStyle(Phreak.green)
                                } else {
                                    Button("Crack on device") { crack(n) }
                                        .font(.caption2).tint(Phreak.cyan)
                                }
                            }
                        }
                    }
                    PrimaryActionButton(title: "Copy mfkey64 Commands", systemImage: "doc.on.clipboard", tint: Phreak.cyan) {
                        let cmds = nonces.filter { !$0.at.isEmpty }.map { "mfkey64 \($0.uid) \($0.nt) \($0.nr) \($0.ar) \($0.at)" }
                        UIPasteboard.general.string = cmds.joined(separator: "\n")
                    }
                } header: { SectionLabel("Extracted Auth Nonces", "key.fill", Phreak.amber) }
            }

            if !frames.isEmpty {
                Section {
                    ForEach(frames) { f in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: f.isTx ? "arrow.up.right" : "arrow.down.left")
                                .foregroundStyle(f.isTx ? Phreak.cyan : Phreak.amber)
                                .font(.caption)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(f.bytes.hex).font(.caption2.monospaced()).textSelection(.enabled)
                                Text(f.decoded).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: { SectionLabel("Frames (\(frames.count))", "list.bullet.rectangle", Phreak.cyan) }
            }
        }
        .navigationTitle("HF Trace")
        .phreakBackground()
        .fileExporter(isPresented: $showExporter, document: traceDoc, contentType: .data, defaultFilename: "capture.trace") { _ in }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data]) { result in
            guard case .success(let url) = result, url.startAccessingSecurityScopedResource() else { return }
            defer { url.stopAccessingSecurityScopedResource() }
            guard let data = try? Data(contentsOf: url) else { return }
            frames = decodePm3Trace(data)
            nonces = extractHf14aNonces(frames)
            crackedKeys = [:]
            status = "Loaded \(frames.count) frame(s) from \(url.lastPathComponent)"
        }
    }

    private func apply(_ buf: Data, label: String) {
        frames = parseHf14aFrameBuffer(buf)
        nonces = extractHf14aNonces(frames)
        crackedKeys = [:]
        status = "\(label): \(frames.count) frame(s), \(nonces.count) auth nonce set(s)"
    }

    private func crack(_ n: Hf14aNonce) {
        guard let uid = Data(hex: n.uid), let nt = Data(hex: n.nt),
              let nr = Data(hex: n.nr), let ar = Data(hex: n.ar), let at = Data(hex: n.at) else { return }
        if let key = MfcCrypto.key64Recover(uid: uid, nt: nt, nr: nr, ar: ar, at: at) {
            crackedKeys[n.id] = key
        } else {
            model.error = "mfkey64: no key recovered"
        }
    }
}

struct TraceFileDocument: FileDocument {
    static var readableContentTypes: [UTType] = [.data]
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
