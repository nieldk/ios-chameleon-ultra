import Foundation

@MainActor
public protocol Transport: AnyObject {
    var onReceive: ((Data) -> Void)? { get set }
    func write(_ data: Data)
}

public enum ClientError: LocalizedError, Equatable {
    case notConnected, timeout, badReply
    case status(UInt16)

    public var errorDescription: String? {
        switch self {
        case .notConnected: return "Not connected"
        case .timeout: return "No response from device"
        case .badReply: return "Unexpected reply"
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
        finish(.failure(ClientError.notConnected))
    }

    public func send(_ cmd: Cmd, _ data: Data = Data(), timeout: Double = 5,
                     ok: Set<UInt16> = [Status.success]) async throws -> Frame {
        await acquire()
        defer { release() }
        guard let transport else { throw ClientError.notConnected }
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
        guard ok.contains(reply.status) else { throw ClientError.status(reply.status) }
        return reply
    }

    /// Fire-and-forget: for commands where the device disconnects/reboots
    /// before it can reply (e.g. ENTER_BOOTLOADER's send_cmd_auto(close=True)).
    public func sendNoReply(_ cmd: Cmd, _ data: Data = Data()) {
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
            transport.onReceive = handler
        } else {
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
