import Foundation

// MARK: - GDB gateway (Phreakbyte-only standalone mode: StandaloneMode.gdbGateway)
//
// Confirmed against current upstream firmware/application/src/utils/gdb_rsp.c
// and standalone_modes/mode_gdb_gateway.c: once armed, the whole link (BLE NUS
// or USB) stops speaking the framed CLI protocol and carries raw GDB Remote
// Serial Protocol bytes -- standard `$payload#cc` packets with `+`/`-` acks --
// until a `monitor disarm` (or `monitor reset`, or a power cycle). This file
// implements that protocol directly against Client's raw transport hooks,
// rather than wrapping gdb/gdbserver, since there's no RSP TCP endpoint here:
// the phone *is* the RSP client.
//
// Scope note: the firmware server never emits RLE ('*') compression in replies
// (confirmed by grep -- `send_payload`/`mon_reply` never use it), so RLE
// decoding isn't implemented. ARM Thumb-2 disassembly (the Sailfish app bundles
// Capstone for that) and hardware breakpoints/watchpoints (Z/z -- only
// meaningful if the firmware was built with CONFIG_GDB_GATEWAY_EXEC, which
// can't be confirmed from the host side) are both out of scope for this pass;
// `resume()`/`detach()` and `monitor` commands (including `monitor info`,
// which reports whether exec support is compiled in) all work regardless.

public enum GdbRspError: LocalizedError {
    case notArmed, timeout, malformed, deviceRefused

    public var errorDescription: String? {
        switch self {
        case .notArmed: return "GDB gateway is not armed"
        case .timeout: return "No reply from the GDB gateway"
        case .malformed: return "Malformed RSP reply"
        case .deviceRefused: return "Gateway rejected the request"
        }
    }
}

@MainActor
public final class GdbRspSession: ObservableObject {
    @Published public private(set) var armed = false
    /// Human-readable trace: both our requests and the device's replies,
    /// including unsolicited packets (e.g. a stop reply after `resume()`).
    @Published public private(set) var log: [String] = []

    private var client: Client
    private var rxBuf = Data()
    private var ackCont: CheckedContinuation<Bool, Never>?
    private var replyCont: CheckedContinuation<Data, Error>?

    public init(client: Client) { self.client = client }

    /// Re-targets this session at a different `Client` (e.g. once the real,
    /// connected client becomes available after SwiftUI construction). Only
    /// safe to call while not armed.
    public func attach(_ c: Client) {
        guard !armed else { return }
        client = c
    }

    /// Puts the device into the GDB gateway standalone mode (host opt-in
    /// required: the gateway can program flash) and switches this session's
    /// link to raw RSP framing.
    ///
    /// Two device commands, not one -- matches Sailfish's gdbArm()/
    /// standaloneTrigger() exactly. STANDALONE_SET_MODE only *selects* which
    /// mode is configured; the mode's on_enter() (gdb_rsp_enter(), which sets
    /// the m_active flag gdb_rsp_active() gates RX routing on) only runs on a
    /// separate STANDALONE_TRIGGER. Without it the device never actually
    /// switches its link to RSP -- it keeps parsing our raw GDB bytes as
    /// (garbage) framed CLI and silently drops them, which looks from here
    /// like "armed" (SET_MODE itself acked success) but gets no reply to
    /// anything, ever.
    public func arm() async throws {
        _ = try await client.standaloneSetMode(.gdbGateway, hostOptedIn: true)
        try await client.standaloneTrigger()
        rxBuf.removeAll()
        client.setRawReceiver { [weak self] in self?.feed($0) }
        armed = true
        note("armed -- link is now GDB RSP")
    }

    /// Restores this side's framed-CLI reception. Does NOT itself tell the
    /// device to leave the gateway -- send `monitor("disarm")` first (or
    /// power-cycle/reconnect) so the device's link matches.
    public func leaveLocally() {
        client.setRawReceiver(nil)
        armed = false
        note("link restored to CLI framing")
    }

    // MARK: - High-level operations (all confirmed against gdb_rsp.c's dispatch())

    /// `qRcmd` -- runs a `monitor <command>` and returns its decoded text
    /// reply (e.g. "help", "info", "unlock-app", "lock", "disarm", "reset").
    ///
    /// `disarm`/`reset` are special, and this matches Sailfish's
    /// GdbClient::monitor() exactly -- wire mechanism and all: both just send
    /// `qRcmd,<hex>` and, on a non-empty reply, schedule `leaveLocally()`
    /// after a fixed 400ms (`QTimer::singleShot(400, ...)` there). Sailfish's
    /// own disarm handling carries a built-in admission that this isn't
    /// fully trustworthy -- its empty-reply branch for `disarm` specifically
    /// says "This firmware has no 'monitor disarm'. Disarm with the device
    /// button, or reboot from the pull-down menu." Hardware testing here
    /// bore that out further: `monitor disarm`'s deferred exit
    /// (do_monitor() -> app_standalone_request_disarm() -> consumed on the
    /// next app_standalone_tick() -> transition_disarm()) did not actually
    /// leave the gateway on this firmware build (LEDs stayed on the
    /// gateway's armed color; only a reboot -- which resets standalone state
    /// unconditionally in app_standalone_init() -- actually cleared it).
    /// `monitor reset` reboots the device outright (delayed_reset()), which
    /// is unconditional and doesn't depend on that deferred-tick path at
    /// all, so it's the reliable one; see GdbGatewayView's "Reboot Device"
    /// button. `disarm` is kept here since it's a legitimate thing to try
    /// (and matches the reference client), but nothing on either client can
    /// make a firmware-side transition happen if the firmware isn't running
    /// it -- no amount of client-side confirmation or retrying fixes that,
    /// so this doesn't attempt any.
    @discardableResult
    public func monitor(_ command: String) async throws -> String {
        let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let hex = Data(cmd.utf8).map { String(format: "%02x", $0) }.joined()
        let reply = try await exchange(Data(("qRcmd," + hex).utf8))
        guard !reply.isEmpty else { throw GdbRspError.deviceRefused }
        if cmd == "disarm" || cmd == "reset" {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 400_000_000)
                self?.leaveLocally()
            }
        }
        if reply == Data("OK".utf8) { return "OK" }
        guard let text = Self.hexDecodeASCII(reply) else { throw GdbRspError.malformed }
        return text
    }

    /// `m addr,length` -- a single round trip. do_mem_read() in gdb_rsp.c
    /// clamps the reply to GDB_MEM_READ_MAX (PacketSize/2) regardless of what
    /// was asked for, so this silently returns fewer bytes than requested
    /// for anything over that -- use `readRange()` for longer reads.
    public func readMemory(addr: UInt32, length: Int) async throws -> Data {
        let req = String(format: "m%x,%x", addr, length)
        let reply = try await exchange(Data(req.utf8))
        if reply.first == UInt8(ascii: "E") { throw GdbRspError.deviceRefused }
        guard let data = Self.hexDecodeBytes(reply) else { throw GdbRspError.malformed }
        return data
    }

    /// GDB_MEM_READ_MAX (gdb_rsp.c): PacketSize/2, PacketSize defaulting to
    /// CONFIG_GDB_GATEWAY_PKT = 0x200 -- this session doesn't negotiate
    /// qSupported PacketSize at arm time, so this is the firmware's stock
    /// default rather than a live value.
    private static let maxReadChunk = 256

    /// Reads an arbitrary-length range by chunking across `readMemory` calls,
    /// the way Sailfish's GdbClient::readRange()/readChunk() do -- what
    /// `readMemory` alone can't do for anything past one PacketSize/2 chunk.
    /// Used for memory dumps and disassembly, both of which can run well
    /// past 256 bytes.
    public func readRange(addr: UInt32, length: Int) async throws -> Data {
        var out = Data()
        var offset = 0
        while offset < length {
            let n = min(Self.maxReadChunk, length - offset)
            let chunk = try await readMemory(addr: addr &+ UInt32(offset), length: n)
            guard chunk.count == n else { throw GdbRspError.malformed }
            out.append(chunk)
            offset += n
        }
        return out
    }

    /// Thumb-2 (Cortex-M4F) disassembly of a memory range via the bundled
    /// Capstone ARM backend (Disassembler.swift/CCapstoneARM) -- matches
    /// GdbClient::disassemble() (gdbclient.cpp): same 2048-byte cap, same
    /// Thumb-bit-clear on the address before reading.
    public func disassemble(addr: UInt32, length: Int) async throws -> [DisasmLine] {
        let base = addr & ~1
        let data = try await readRange(addr: base, length: min(length, 2048))
        return Disassembler.decodeThumb2([UInt8](data), base: base)
    }

    /// `M addr,length:XX..` -- writes RAM/flash-mapped memory via the
    /// gateway's hex-encoded write (not the binary `X` variant -- the
    /// firmware only implements `M`).
    public func writeMemory(addr: UInt32, data: Data) async throws {
        let hex = data.map { String(format: "%02x", $0) }.joined()
        let req = String(format: "M%x,%x:", addr, data.count) + hex
        let reply = try await exchange(Data(req.utf8))
        guard reply == Data("OK".utf8) else { throw GdbRspError.deviceRefused }
    }

    /// `g` -- r0-r15 + xPSR, 17 words. All-zero (not an error) while running;
    /// only meaningful once halted under exec support.
    public func readRegisters() async throws -> [UInt32] {
        let reply = try await exchange(Data("g".utf8))
        guard reply.count == 17 * 8, let bytes = Self.hexDecodeBytes(reply) else {
            throw GdbRspError.malformed
        }
        return stride(from: 0, to: bytes.count, by: 4).map { i in
            UInt32(bytes[i]) | (UInt32(bytes[i + 1]) << 8) | (UInt32(bytes[i + 2]) << 16) | (UInt32(bytes[i + 3]) << 24)
        }
    }

    /// `c` -- resume. The firmware acks immediately and reports the actual
    /// stop (e.g. "S05") asynchronously once a breakpoint fires, which (if
    /// exec support is compiled in) shows up in `log` rather than as this
    /// call's return value -- `continue` is genuinely fire-and-forget here.
    public func resume() async throws {
        try await sendAcked(Data("c".utf8))
        note("-> resumed (stop reply, if any, will appear above as a device line)")
    }

    /// `D` -- detach: the firmware resumes the core, clears breakpoints and
    /// flushes pending flash writes, but the gateway itself stays armed.
    public func detach() async throws {
        let reply = try await exchange(Data("D".utf8))
        guard reply == Data("OK".utf8) else { throw GdbRspError.deviceRefused }
    }

    // MARK: - Packet exchange

    /// Sends one packet, waits for the `+` ack (retrying up to 3x), then
    /// waits for the following reply packet.
    ///
    /// The reply continuation is registered *before* the ack is awaited,
    /// not after: the device's `+` and its `$reply#cc` can arrive bundled in
    /// the same BLE write/notification, and `feed()` only forwards a decoded
    /// packet to `replyCont` if one is already waiting -- registering it
    /// first avoids a race where a same-chunk reply would otherwise be
    /// logged as "unsolicited" and dropped.
    private func exchange(_ payload: Data, timeout: Double = 4) async throws -> Data {
        guard armed else { throw GdbRspError.notArmed }
        note("-> " + (String(data: payload, encoding: .ascii) ?? payload.hex))
        let reply = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            replyCont = cont
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.sendAcked(payload, timeout: timeout)
                } catch {
                    guard let c = self.replyCont else { return }   // reply already arrived first
                    self.replyCont = nil
                    c.resume(throwing: error)
                    return
                }
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    guard let self, let c = self.replyCont else { return }
                    self.replyCont = nil
                    c.resume(throwing: GdbRspError.timeout)
                }
            }
        }
        note("<- " + (String(data: reply, encoding: .ascii) ?? reply.hex))
        return reply
    }

    /// Sends one packet and waits only for its `+`/`-` ack, retrying on
    /// timeout or nack. Used directly by `resume()`, which has no synchronous
    /// reply to wait for.
    private func sendAcked(_ payload: Data, timeout: Double = 3) async throws {
        guard armed else { throw GdbRspError.notArmed }
        let escaped = Self.escape(payload)
        // RSP checksum is over the packet-data field as transmitted (i.e.
        // post-escaping), matching gdb_rsp.c's m_csum accumulation over the
        // raw bytes between '$' and '#' -- NOT over the pre-escape payload.
        let csum = Self.checksum(escaped)
        var pkt = Data([UInt8(ascii: "$")])
        pkt.append(escaped)
        pkt.append(UInt8(ascii: "#"))
        pkt.append(contentsOf: Array(String(format: "%02x", csum).utf8))
        for attempt in 0..<3 {
            note("TX " + pkt.hex)
            client.rawWrite(pkt)
            let acked = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                ackCont = cont
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    guard let self, let c = self.ackCont else { return }
                    self.ackCont = nil
                    c.resume(returning: false)
                }
            }
            if acked { return }
            if attempt == 2 { throw GdbRspError.timeout }
        }
    }

    /// Feeds raw bytes received from the transport while armed. Strips `+`/`-`
    /// acks, assembles `$payload#cc` packets, verifies the checksum, acks
    /// every well-formed packet (standard RSP), and routes the decoded
    /// payload to whichever continuation is waiting -- or, if none is
    /// waiting (an unsolicited stop reply after `resume()`), appends it to
    /// `log` instead.
    private func feed(_ data: Data) {
        note("RX " + data.hex)
        rxBuf.append(data)
        while true {
            while let first = rxBuf.first, first == UInt8(ascii: "+") || first == UInt8(ascii: "-") {
                rxBuf.removeFirst()
                if let c = ackCont {
                    ackCont = nil
                    c.resume(returning: first == UInt8(ascii: "+"))
                }
            }
            guard let dollar = rxBuf.firstIndex(of: UInt8(ascii: "$")) else { return }
            if dollar > rxBuf.startIndex { rxBuf.removeSubrange(rxBuf.startIndex..<dollar) }
            guard let hash = rxBuf.firstIndex(of: UInt8(ascii: "#")) else { return }
            guard rxBuf.count >= hash + 3 else { return }   // need the 2 checksum hex chars
            let payload = Data(rxBuf[(rxBuf.startIndex + 1)..<hash])
            let csumHex = String(decoding: rxBuf[(hash + 1)...(hash + 2)], as: UTF8.self)
            rxBuf.removeSubrange(rxBuf.startIndex...(hash + 2))

            client.rawWrite(Data([UInt8(ascii: "+")]))   // ack every well-formed packet
            guard String(format: "%02x", Self.checksum(payload)) == csumHex.lowercased(),
                  let decoded = Self.unescape(payload) else { continue }

            if let c = replyCont {
                replyCont = nil
                c.resume(returning: decoded)
            } else {
                note("<- (async) " + (String(data: decoded, encoding: .ascii) ?? decoded.hex))
            }
        }
    }

    private func note(_ s: String) {
        log.append(s)
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }

    // MARK: - RSP byte-level helpers

    private static func checksum(_ d: Data) -> UInt8 {
        d.reduce(UInt8(0)) { $0 &+ $1 }
    }

    /// Escapes `#`, `$`, `}` and `*` as `}` + (byte ^ 0x20), per the RSP spec.
    private static func escape(_ d: Data) -> Data {
        var out = Data()
        out.reserveCapacity(d.count)
        for b in d {
            switch b {
            case UInt8(ascii: "#"), UInt8(ascii: "$"), UInt8(ascii: "}"), UInt8(ascii: "*"):
                out.append(UInt8(ascii: "}"))
                out.append(b ^ 0x20)
            default:
                out.append(b)
            }
        }
        return out
    }

    private static func unescape(_ d: Data) -> Data? {
        var out = Data()
        out.reserveCapacity(d.count)
        var it = d.makeIterator()
        while let b = it.next() {
            if b == UInt8(ascii: "}") {
                guard let n = it.next() else { return nil }
                out.append(n ^ 0x20)
            } else {
                out.append(b)
            }
        }
        return out
    }

    private static func hexDecodeBytes(_ d: Data) -> Data? {
        guard d.count % 2 == 0 else { return nil }
        var out = Data()
        out.reserveCapacity(d.count / 2)
        var it = d.makeIterator()
        while let hi = it.next(), let lo = it.next() {
            guard let h = hexVal(hi), let l = hexVal(lo) else { return nil }
            out.append((h << 4) | l)
        }
        return out
    }

    private static func hexDecodeASCII(_ d: Data) -> String? {
        guard let bytes = hexDecodeBytes(d) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func hexVal(_ c: UInt8) -> UInt8? {
        switch c {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return c - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return c - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return c - UInt8(ascii: "A") + 10
        default: return nil
        }
    }
}
