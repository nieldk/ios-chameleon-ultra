import SwiftUI
import ChameleonKit

/// Ports the Sailfish app's GdbPage, including ARM Thumb-2 disassembly (via
/// the same bundled Capstone ARM backend, ChameleonKit/CCapstoneARM, reached
/// through ChameleonKit/Disassembler.swift) and its region-preset picker.
/// Still out of scope: hardware breakpoint/watchpoint controls (Z/z -- only
/// meaningful if the firmware was built with CONFIG_GDB_GATEWAY_EXEC, which
/// can't be confirmed from the host side). Everything else -- arming, memory
/// read/write, registers, monitor commands, resume, detach -- is a real GDB
/// Remote Serial Protocol client (ChameleonKit/GdbRsp.swift), talking the
/// same wire protocol as upstream firmware/utils/gdb_rsp.c, shown here as a
/// console rather than a register/memory grid.
struct GdbGatewayView: View {
    @EnvironmentObject var model: AppModel
    // Owned by AppModel (app-lifetime), not constructed here -- arming must
    // survive navigating away to another tab. See AppModel.gdbSession's doc
    // comment: Sailfish's GdbPage explicitly does NOT disarm on navigating
    // away ("other pages pause until you disarm here, with the button, or by
    // rebooting the device"); a page-scoped session previously recreated
    // itself (and silently called leaveLocally() on disappear) every time
    // this view left the screen, which desynced the app from the device --
    // the app believed it was back on CLI framing while the device was still
    // actually armed, with nothing left able to tell it to leave since the
    // object receiving its replies had been torn down.
    @ObservedObject var session: GdbRspSession
    @State private var memAddr = "20000000"
    @State private var memLen = "64"
    @State private var memRegion = "Custom"
    @State private var disasm: [DisasmLine] = []
    @State private var writeAddr = ""
    @State private var writeHex = ""
    @State private var monitorCmd = "info"
    @State private var registers: [UInt32] = []
    @State private var memDump = ""
    @State private var busy = false
    @State private var showRebootConfirm = false

    private struct MemoryRegion { let label: String; let addr: String?; let len: Int }

    // Same presets as GdbPage.qml's Region ComboBox (firmware memory map:
    // utils/gdb_rsp.c's write window plus the nRF52's FICR/UICR and the
    // Cortex-M vector table/SRAM base). "Custom" leaves address/length alone.
    private static let memoryRegions: [MemoryRegion] = [
        MemoryRegion(label: "Custom", addr: nil, len: 0),
        MemoryRegion(label: "Vector table (0x00000000)", addr: "00000000", len: 256),
        MemoryRegion(label: "Application (0x00027000)", addr: "00027000", len: 256),
        MemoryRegion(label: "FDS storage (0x000C7000)", addr: "000C7000", len: 256),
        MemoryRegion(label: "Bootloader (0x000F3000)", addr: "000F3000", len: 256),
        MemoryRegion(label: "FICR (0x10000000)", addr: "10000000", len: 256),
        MemoryRegion(label: "UICR (0x10001000)", addr: "10001000", len: 256),
        MemoryRegion(label: "RAM (0x20000000)", addr: "20000000", len: 256),
    ]

    var body: some View {
        Form {
            Section {
                if !session.armed {
                    Text("Arming switches this device's whole link to raw GDB RSP — "
                         + "every other screen stops working until you disarm.")
                        .font(.footnote).foregroundStyle(.secondary)
                    PrimaryActionButton(title: "Arm Gateway", systemImage: "ladybug", tint: Phreak.violet, disabled: busy) {
                        run { try await session.arm() }
                    }
                } else {
                    Label("Armed — link is GDB RSP", systemImage: "ladybug.fill")
                        .foregroundStyle(Phreak.violet)
                    // `monitor disarm`'s deferred exit is not reliable on current
                    // firmware (confirmed on hardware: LEDs stayed on the gateway's
                    // armed color after a successful disarm reply). `monitor reset`
                    // reboots the device outright, which is unconditional and
                    // doesn't depend on that same deferred path, so it's the one
                    // that actually works -- matches Sailfish's own disclaimer on
                    // this exact command ("This firmware has no 'monitor disarm'.
                    // Disarm with the device button, or reboot from the pull-down
                    // menu.") and its separate, dedicated "Reboot device" menu item.
                    Text("If 'monitor disarm' doesn't actually leave the gateway (check the LEDs), use Reboot Device instead.")
                        .font(.footnote).foregroundStyle(.secondary)
                    HStack {
                        Button("monitor disarm") { run { _ = try await session.monitor("disarm") } }
                        Spacer()
                        Button("Force local disconnect") { session.leaveLocally() }.foregroundStyle(Phreak.red)
                    }
                    .disabled(busy)
                    Button(role: .destructive) {
                        showRebootConfirm = true
                    } label: {
                        Label("Reboot Device", systemImage: "arrow.clockwise.circle")
                    }
                    .disabled(busy)
                    .confirmationDialog("Reboot the device? This drops the connection.",
                                        isPresented: $showRebootConfirm, titleVisibility: .visible) {
                        Button("Reboot", role: .destructive) { run { _ = try await session.monitor("reset") } }
                    }
                }
            } header: { SectionLabel("Gateway", "ladybug", Phreak.violet) }

            if session.armed {
                Section("Monitor Command") {
                    TextField("e.g. info, help, unlock-app, lock, reset", text: $monitorCmd)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    PrimaryActionButton(title: "Send monitor \(monitorCmd)", systemImage: "terminal", tint: Phreak.cyan, disabled: busy) {
                        run { _ = try await session.monitor(monitorCmd) }
                    }
                }

                Section("Read Memory") {
                    // Same regions GdbPage.qml's preset ComboBox offers, over
                    // the same default lengths (256 bytes each).
                    Picker("Region", selection: $memRegion) {
                        ForEach(Self.memoryRegions, id: \.label) { region in Text(region.label).tag(region.label) }
                    }
                    .onChange(of: memRegion) { _, label in
                        guard let region = Self.memoryRegions.first(where: { $0.label == label }), let addr = region.addr else { return }
                        memAddr = addr
                        memLen = String(region.len)
                    }
                    HStack {
                        TextField("address (hex)", text: $memAddr).autocorrectionDisabled()
                        TextField("length", text: $memLen).keyboardType(.numberPad)
                    }
                    HStack {
                        Button("Read") {
                            run {
                                guard let addr = UInt32(memAddr, radix: 16), let len = Int(memLen), len > 0 else { return }
                                disasm = []
                                let d = try await session.readRange(addr: addr, length: len)
                                memDump = d.hex
                            }
                        }
                        Spacer()
                        Button("Disasm") {
                            run {
                                guard let addr = UInt32(memAddr, radix: 16), let len = Int(memLen), len > 0 else { return }
                                memDump = ""
                                disasm = try await session.disassemble(addr: addr, length: len)
                            }
                        }
                    }
                    .disabled(busy)
                    if !memDump.isEmpty { Text(memDump).font(.caption.monospaced()).textSelection(.enabled) }
                }

                if !disasm.isEmpty {
                    Section("Disassembly (Thumb-2)") {
                        ForEach(disasm) { line in
                            Text("\(line.addr)  \((line.bytes + "         ").prefix(9))  \(line.text)")
                                .font(.caption.monospaced())
                        }
                    }
                }

                Section("Write Memory") {
                    TextField("address (hex)", text: $writeAddr).autocorrectionDisabled()
                    TextField("data (hex bytes)", text: $writeHex).autocorrectionDisabled()
                    PrimaryActionButton(title: "Write", systemImage: "square.and.pencil", tint: Phreak.amber, disabled: busy) {
                        run {
                            guard let addr = UInt32(writeAddr, radix: 16), let d = Data(hex: writeHex) else { return }
                            try await session.writeMemory(addr: addr, data: d)
                        }
                    }
                }

                Section("Registers / Execution") {
                    PrimaryActionButton(title: "Read Registers", systemImage: "cpu", tint: Phreak.cyan, disabled: busy) {
                        run { registers = try await session.readRegisters() }
                    }
                    if !registers.isEmpty {
                        let names = (0..<13).map { "r\($0)" } + ["sp", "lr", "pc", "xpsr"]
                        ForEach(registers.indices, id: \.self) { i in
                            Text("\(names[i]) = 0x\(String(format: "%08X", registers[i]))").font(.caption.monospaced())
                        }
                        Text("All-zero means the core is running, not halted — hardware breakpoints aren't ported in this build.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Resume (c)") { run { try await session.resume() } }
                        Spacer()
                        Button("Detach (D)") { run { try await session.detach() } }
                    }
                    .disabled(busy)
                }
            }

            // Outside the `session.armed` gate deliberately: the log is what
            // shows whether a disarm/reset attempt actually got a reply, and
            // it needs to stay visible after disconnecting to go check the
            // device's LEDs, or after armed flips false for any other reason
            // -- hiding it right when you need it to see what happened was
            // the actual bug behind "I can't see the console".
            if !session.log.isEmpty {
                Section("Console") {
                    ForEach(Array(session.log.suffix(100).enumerated()), id: \.offset) { _, line in
                        Text(line).font(.caption.monospaced()).foregroundStyle(line.hasPrefix("->") ? Phreak.cyan : .primary)
                    }
                }
            }
        }
        .navigationTitle("GDB Gateway")
        .phreakBackground()
    }

    private func run(_ op: @escaping () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do { try await op() } catch { model.error = error.localizedDescription }
        }
    }
}
