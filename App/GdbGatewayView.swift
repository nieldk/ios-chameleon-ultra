import SwiftUI
import ChameleonKit

/// Ports the Sailfish app's GdbPage, minus two pieces that are genuinely out
/// of scope for this pass: ARM Thumb-2 disassembly (the Sailfish app bundles
/// Capstone for that) and hardware breakpoint/watchpoint controls (Z/z --
/// only meaningful if the firmware was built with CONFIG_GDB_GATEWAY_EXEC,
/// which can't be confirmed from the host side). Everything else -- arming,
/// memory read/write, registers, monitor commands, resume, detach -- is a
/// real GDB Remote Serial Protocol client (ChameleonKit/GdbRsp.swift),
/// talking the same wire protocol as upstream firmware/utils/gdb_rsp.c,
/// shown here as a console rather than a register/memory grid.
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
    @State private var writeAddr = ""
    @State private var writeHex = ""
    @State private var monitorCmd = "info"
    @State private var registers: [UInt32] = []
    @State private var memDump = ""
    @State private var busy = false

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
                    if session.disarming {
                        Label("Disarming — confirming the device actually left the gateway…", systemImage: "hourglass")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    HStack {
                        // monitor()/confirmLeft() keep `armed` true until the device
                        // actually answers a plain CLI command again -- do_monitor("disarm")
                        // flushes buffered flash writes before it even flags the mode
                        // exit, which has no fixed bound, so calling leaveLocally() here
                        // would just race ahead of reality on any session that wrote memory.
                        Button("monitor disarm") { run { _ = try await session.monitor("disarm") } }
                            .disabled(busy || session.disarming)
                        Spacer()
                        // Deliberately left enabled even while disarming: this is the
                        // escape hatch if confirmLeft()'s probing gives up (device
                        // dropped the link, rebooted, etc.) without ever confirming.
                        Button("Force local disconnect") { session.leaveLocally() }.foregroundStyle(Phreak.red)
                    }
                    .disabled(busy)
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
                    HStack {
                        TextField("address (hex)", text: $memAddr).autocorrectionDisabled()
                        TextField("length", text: $memLen).keyboardType(.numberPad)
                    }
                    PrimaryActionButton(title: "Read", systemImage: "doc.text.magnifyingglass", tint: Phreak.cyan, disabled: busy) {
                        run {
                            guard let addr = UInt32(memAddr, radix: 16), let len = Int(memLen) else { return }
                            let d = try await session.readMemory(addr: addr, length: len)
                            memDump = d.hex
                        }
                    }
                    if !memDump.isEmpty { Text(memDump).font(.caption.monospaced()).textSelection(.enabled) }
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
