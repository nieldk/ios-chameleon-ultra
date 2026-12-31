import Foundation

extension Client {
    /// Reboots into the Nordic Secure DFU bootloader; the device replies to
    /// nothing after this (send_cmd_auto(..., close=True) upstream) and the
    /// BLE link drops within a few hundred ms as it resets.
    public func enterBootloader() {
        sendNoReply(.enterBootloader)
    }

    /// Reboots into the standalone UF2 mass-storage flasher (Phreakbyte-only
    /// `hw flasher` mode); the CLI port disappears and a drive appears.
    public func enterFlasher() async throws {
        _ = try await send(.enterFlasher, Data(), timeout: 15, ok: [Status.success])
    }

    public func getBootloaderVersion() async throws -> UInt32? {
        let r = try await send(.getBootloaderVersion, Data(), ok: [Status.success])
        if r.data.count == 4 {
            return (UInt32(r.data[0]) << 24) | (UInt32(r.data[1]) << 16) | (UInt32(r.data[2]) << 8) | UInt32(r.data[3])
        } else if r.data.count == 2 {
            return (UInt32(r.data[0]) << 8) | UInt32(r.data[1])
        }
        return nil
    }

    public func getDfuAppVersion() async throws -> UInt32 {
        let r = try await send(.getDfuAppVersion, Data(), ok: [Status.success])
        guard r.data.count == 4 else { throw ClientError.badReply }
        return (UInt32(r.data[0]) << 24) | (UInt32(r.data[1]) << 16) | (UInt32(r.data[2]) << 8) | UInt32(r.data[3])
    }

    /// Factory-resets flash data storage (slots, settings, everything) -- the
    /// device replies first, then the Python CLI closes its own connection
    /// (the firmware doesn't reboot by itself here, unlike enterBootloader).
    public func wipeFds() async throws {
        _ = try await send(.wipeFds, Data(), timeout: 10, ok: [Status.success])
    }

    public struct HeapInfo: Sendable { public let free: UInt32, total: UInt32 }

    /// Device heap usage (chameleon_cmd.py's get_free_memory: "!II" free/total).
    public func freeMemory() async throws -> HeapInfo {
        let d = [UInt8](try await send(.getFreeMemory, Data(), ok: [Status.success]).data)
        guard d.count >= 8 else { throw ClientError.badReply }
        return HeapInfo(free: rd32(d[0..<4]), total: rd32(d[4..<8]))
    }

    public struct BleBenchResult: Sendable { public let totalBytes: Int, elapsedMs: Int }

    /// Link-throughput probe: asks the device to return `nbytes` (<=4096) in
    /// one response, so the caller can time the round trip; content is
    /// meaningless, only size/timing matters.
    public func bleBench(bytes: Int) async throws -> BleBenchResult {
        let n = UInt16(max(0, min(4096, bytes)))
        let start = Date()
        let r = try await send(.bleBench, Data(be16(n)), timeout: 15, ok: [Status.success])
        let elapsed = Int(Date().timeIntervalSince(start) * 1000)
        return BleBenchResult(totalBytes: r.data.count, elapsedMs: elapsed)
    }

    public struct Hf14aConfig: Sendable, Equatable {
        public var bcc: Int8 = 0, cl2: Int8 = 0, cl3: Int8 = 0, rats: Int8 = 0
        public init() {}
    }

    /// Gets the firmware's HF14A anticollision config (BCC/CL2/CL3/RATS
    /// behavior overrides for magic-card emulation quirks) -- 4 signed bytes,
    /// matching chameleon_cmd.py's `!bbbb` struct format exactly.
    public func hf14aGetConfig() async throws -> Hf14aConfig {
        let r = try await send(.hf14aGetConfig, Data(), ok: [Status.success])
        guard r.data.count == 4 else { throw ClientError.badReply }
        var c = Hf14aConfig()
        (c.bcc, c.cl2, c.cl3, c.rats) = (Int8(bitPattern: r.data[0]), Int8(bitPattern: r.data[1]),
                                         Int8(bitPattern: r.data[2]), Int8(bitPattern: r.data[3]))
        return c
    }

    public func hf14aSetConfig(_ c: Hf14aConfig) async throws {
        let bytes = [c.bcc, c.cl2, c.cl3, c.rats].map { UInt8(bitPattern: $0) }
        _ = try await send(.hf14aSetConfig, Data(bytes), ok: [Status.success])
    }
}
