import Foundation

@MainActor
public protocol Transport: AnyObject {
    var onReceive: ((Data) -> Void)? { get set }
    func write(_ data: Data)
}

public enum ClientError: LocalizedError, Equatable {
    case notConnected, timeout, badReply, gatewayOwnsLink
    case status(UInt16)

    public var errorDescription: String? {
        switch self {
        case .notConnected: return "Not connected"
        case .timeout: return "No response from device"
        case .badReply: return "Unexpected reply"
        case .gatewayOwnsLink: return "GDB gateway owns the link"
        case .status(let s): return Status.text(s)
        }
    }
}

// one command in flight, others wait in FIFO order
@MainActor
public final class Client {
    private var transport: Transport?
    private var parser = FrameParser()
    private var pending: (cmd: UInt16, id: Int, cont: CheckedContinuation<Frame, Error>)?
    private var nextID = 0
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// True from setRawReceiver(handler) until setRawReceiver(nil) -- i.e.
    /// while the GDB gateway (or anything else bypassing framed CLI) owns
    /// the link. Matches ChameleonBle::sendCommand's own guard ("Armed GDB
    /// gateway: the link carries RSP, CLI frames would be garbage"): without
    /// it, a framed command sent during this window -- including the brief
    /// gap after a successful `monitor disarm` reply, before the device has
    /// actually left the gateway on its next standalone tick -- writes
    /// garbage onto an RSP-speaking link and then hangs until send()'s own
    /// timeout, since nothing routes its reply back through receive().
    private var rawModeActive = false

    public init() {}

    public func attach(_ t: Transport) {
        detach()
        transport = t
        t.onReceive = { [weak self] in self?.receive($0) }
    }

    public func detach() {
        transport?.onReceive = nil
        transport = nil
        parser.reset()
        // A real disconnect ends any GDB-gateway link state with it -- there's
        // no device left to own it. Matches Sailfish's connectedChanged
        // handler (`if (!m_connected) m_gdb->setActive(false)`). Without this,
        // a disconnect/reconnect while armed would leave rawModeActive stuck
        // true forever (nothing else clears it), so send()/sendNoReply() would
        // keep throwing .gatewayOwnsLink on a fresh connection that was never
        // actually in GDB mode.
        rawModeActive = false
        finish(.failure(ClientError.notConnected))
    }

    public func send(_ cmd: Cmd, _ data: Data = Data(), timeout: Double = 5,
                     ok: Set<UInt16> = [Status.success]) async throws -> Frame {
        let reply = try await transact(cmd, data, timeout: timeout)
        guard ok.contains(reply.status) else { throw ClientError.status(reply.status) }
        return reply
    }

    /// Like send(), but returns the reply whatever its status. For the
    /// scripting bridge and raw tooling, where the caller inspects
    /// frame.status itself (e.g. HF ops reply 0x00, not 0x68).
    public func sendAnyStatus(_ cmd: Cmd, _ data: Data = Data(), timeout: Double = 5) async throws -> Frame {
        try await transact(cmd, data, timeout: timeout)
    }

    private func transact(_ cmd: Cmd, _ data: Data, timeout: Double) async throws -> Frame {
        await acquire()
        defer { release() }
        guard let transport else { throw ClientError.notConnected }
        guard !rawModeActive else { throw ClientError.gatewayOwnsLink }
        parser.reset()
        nextID += 1
        let id = nextID
        var timer: Task<Void, Never>?
        defer { timer?.cancel() }
        let reply: Frame = try await withCheckedThrowingContinuation { cont in
            pending = (cmd.rawValue, id, cont)
            timer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1e9))
                if !Task.isCancelled { self?.finish(.failure(ClientError.timeout), id: id) }
            }
            transport.write(Frame(command: cmd.rawValue, data: data).encoded)
        }
        return reply
    }

    /// Fire-and-forget: for commands where the device disconnects/reboots
    /// before it can reply (e.g. ENTER_BOOTLOADER's send_cmd_auto(close=True)).
    public func sendNoReply(_ cmd: Cmd, _ data: Data = Data()) {
        guard !rawModeActive else { return }
        transport?.write(Frame(command: cmd.rawValue, data: data).encoded)
    }

    private func receive(_ data: Data) {
        for f in parser.feed(data) where f.command == pending?.cmd {
            finish(.success(f))
        }
    }

    /// Routes incoming bytes straight to `handler`, bypassing the framed CLI
    /// parser. Used by the GDB gateway standalone mode: once armed, the whole
    /// link (BLE NUS or USB) stops speaking framed CLI and carries raw GDB
    /// Remote Serial Protocol bytes instead (confirmed against upstream
    /// firmware/utils/gdb_rsp.c). Pass `nil` to restore normal CLI framing.
    public func setRawReceiver(_ handler: ((Data) -> Void)?) {
        guard let transport else { return }
        if let handler {
            rawModeActive = true
            transport.onReceive = handler
        } else {
            rawModeActive = false
            parser.reset()
            transport.onReceive = { [weak self] in self?.receive($0) }
        }
    }

    /// Writes raw bytes straight to the transport, bypassing Frame encoding.
    /// Only meaningful while the device's link has been switched to another
    /// protocol (e.g. GDB RSP via setRawReceiver) that doesn't speak framed CLI.
    public func rawWrite(_ data: Data) {
        transport?.write(data)
    }

    private func finish(_ result: Result<Frame, Error>, id: Int? = nil) {
        guard let p = pending, id == nil || id == p.id else { return }
        pending = nil
        p.cont.resume(with: result)
    }

    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}
