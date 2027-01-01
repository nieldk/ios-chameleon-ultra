import SwiftUI
import ChameleonKit
import UniformTypeIdentifiers

/// Ports the Sailfish app's LogicPage: arm/stop the internal logic analyser,
/// read back edge events and the RC522 SPI register-access log, and draw
/// the same per-channel digital waveform (LogicWaveformSection, in
/// WaveformPlots.swift) with fit/zoom/pan. Events are also listed as text
/// and can be exported as a VCD file (openable in GTKWave/PulseView/
/// Logic 2 etc.) for closer inspection.
struct LogicAnalyzerView: View {
    @EnvironmentObject var model: AppModel
    @State private var selectedSources: Set<LogicSource> = [.hfCS]
    @State private var prescaler = 0   // 16 MHz / 2^prescaler
    @State private var armed = false
    @State private var tickHz: UInt32 = 16_000_000
    @State private var initLevels: UInt8 = 0
    @State private var events: [LogicEvent] = []
    @State private var overflow = false
    @State private var reading = false
    @State private var vcdDoc: VcdDocument?
    @State private var showExporter = false
    @State private var spiEntries: [SpiEntry] = []
    @State private var spiFetching = false
    @State private var status = ""

    static let rateNames: [Int: String] = [0: "16 MHz", 1: "8 MHz", 2: "4 MHz", 3: "2 MHz", 4: "1 MHz"]

    var body: some View {
        Form {
            Section("Sources (internal nets — no probes needed)") {
                ForEach(LogicSource.allCases, id: \.self) { s in
                    Toggle(s.displayName, isOn: Binding(
                        get: { selectedSources.contains(s) },
                        set: { on in if on { selectedSources.insert(s) } else { selectedSources.remove(s) } }))
                }
                Picker("Sample rate", selection: $prescaler) {
                    ForEach([0, 1, 2, 3, 4], id: \.self) { Text(Self.rateNames[$0] ?? "?").tag($0) }
                }
            }
            Section {
                PrimaryActionButton(title: armed ? "Armed — capturing" : "Arm", systemImage: "record.circle",
                                     tint: Phreak.violet, disabled: armed || selectedSources.isEmpty) {
                    model.run {
                        let sources = LogicSource.allCases.filter { selectedSources.contains($0) }
                        let r = try await model.client.logicArm(sources: sources, prescaler: UInt8(prescaler))
                        initLevels = r.initLevels
                        tickHz = r.tickHz
                        armed = true
                        events = []
                        status = "Armed at \(r.tickHz) Hz, initial levels 0x\(String(format: "%02X", r.initLevels))"
                    }
                }
                PrimaryActionButton(title: "Stop", systemImage: "stop.circle", tint: Phreak.red, disabled: !armed) {
                    model.run {
                        let r = try await model.client.logicStop()
                        armed = false
                        overflow = r.overflow
                        status = "Stopped: \(r.count) event(s), \(r.calls) handler call(s)"
                            + (r.overflow ? " — OVERFLOW, capture incomplete" : "")
                    }
                }
                PrimaryActionButton(title: reading ? "Reading…" : "Read Events", systemImage: "waveform",
                                     tint: Phreak.violet, disabled: reading) {
                    reading = true
                    model.run {
                        defer { reading = false }
                        let r = try await model.client.logicReadAll()
                        events = r.events
                        overflow = r.info.overflow
                        status = "\(events.count) event(s)" + (overflow ? " — overflow" : "")
                    }
                }
                if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.secondary) }
            } header: { SectionLabel("Capture", "waveform.path", Phreak.violet) }
            if !events.isEmpty {
                Section("Waveform") {
                    LogicWaveformSection(events: events, tickHz: tickHz, initLevels: initLevels,
                                          channelLabel: { channelName(UInt8($0)) })
                        .listRowInsets(EdgeInsets())
                        .padding(8)
                }
                Section("Events") {
                    Text("\(events.count) edge(s) across \(selectedSources.count) channel(s)")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button { exportVcd() } label: { Label("Export as VCD", systemImage: "square.and.arrow.up") }
                    ForEach(Array(events.prefix(200).enumerated()), id: \.offset) { _, e in
                        Text("t=\(e.ts)  ch\(e.channel) (\(channelName(e.channel)))  \(e.level ? "↑ high" : "↓ low")")
                            .font(.caption.monospaced())
                    }
                    if events.count > 200 { Text("… \(events.count - 200) more (included in VCD export)").font(.caption).foregroundStyle(.secondary) }
                }
            }
            Section("RC522 SPI Register Log") {
                PrimaryActionButton(title: spiFetching ? "Reading…" : "Read SPI Log", systemImage: "list.bullet.rectangle",
                                     tint: Phreak.violet, disabled: spiFetching) {
                    spiFetching = true
                    model.run {
                        defer { spiFetching = false }
                        let r = try await model.client.logicSpiRead(offset: 0, count: 400)
                        spiEntries = r.entries
                        status = "SPI: \(r.total) total" + (r.overflow ? ", overflow" : "") + (r.drops > 0 ? ", \(r.drops) dropped" : "")
                    }
                }
                ForEach(Array(spiEntries.enumerated()), id: \.offset) { _, e in
                    Text(spiText(e)).font(.caption.monospaced())
                }
            }
        }
        .navigationTitle("Logic Analyser")
        .phreakBackground()
        .fileExporter(isPresented: $showExporter, document: vcdDoc, contentType: .plainText, defaultFilename: "logic-capture.vcd") { _ in }
    }

    private func channelName(_ ch: UInt8) -> String {
        let sorted = LogicSource.allCases.filter { selectedSources.contains($0) }
        guard Int(ch) < sorted.count else { return "ch\(ch)" }
        return sorted[Int(ch)].displayName
    }

    private func spiText(_ e: SpiEntry) -> String {
        let name = RC522.registerName(e.reg)
        if e.isBurst {
            let more = e.len > e.data.count ? " (+\(Int(e.len) - e.data.count) more)" : ""
            return "\(e.isRead ? "R" : "W")  \(name) \(e.isRead ? "->" : "<-") \(e.data.hex)\(more)  [\(e.len) B]"
        }
        let v = e.data.first ?? 0
        var txt = "\(e.isRead ? "R" : "W")  \(name) = 0x\(String(format: "%02X", v))"
        if !e.isRead && e.reg == 0x01 {
            txt += " (" + (RC522.commandNames[v & 0x0F] ?? "cmd 0x\(String(format: "%X", v & 0x0F))") + ")"
        }
        if e.repeatCount > 0 { txt += "  x\(e.repeatCount + 1)" }
        return txt
    }

    // Builds a minimal VCD (Value Change Dump) from the captured events so
    // the waveform can be viewed in GTKWave, PulseView, Logic 2, etc.
    private func exportVcd() {
        let sources = LogicSource.allCases.filter { selectedSources.contains($0) }
        let symbols: [Character] = ["!", "\"", "%", "&"]
        var out = "$timescale 1 ns $end\n$scope module logic $end\n"
        for (i, s) in sources.enumerated() where i < symbols.count {
            out += "$var wire 1 \(symbols[i]) \(s.displayName.replacingOccurrences(of: " ", with: "_")) $end\n"
        }
        out += "$upscope $end\n$enddefinitions $end\n#0\n$dumpvars\n"
        for (i, _) in sources.enumerated() where i < symbols.count {
            out += "\((initLevels >> i) & 1)\(symbols[i])\n"
        }
        out += "$end\n"
        // Same tick-unwrap the waveform plot uses, converted to ns via the
        // reported tick rate.
        let nsPerTick = tickHz > 0 ? 1_000_000_000.0 / Double(tickHz) : 1.0
        let ticks = unwrapLogicTicks(events)
        for (i, e) in events.enumerated() {
            guard Int(e.channel) < symbols.count else { continue }
            let ns = UInt64((ticks[i] * nsPerTick).rounded())
            out += "#\(ns)\n\(e.level ? 1 : 0)\(symbols[Int(e.channel)])\n"
        }
        vcdDoc = VcdDocument(text: out)
        showExporter = true
    }
}

struct VcdDocument: FileDocument {
    static var readableContentTypes: [UTType] = [.plainText]
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
