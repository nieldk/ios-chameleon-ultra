import Foundation

// MARK: - Generic standalone-mode framework (CMD 7000 series).
// Covers "Advanced" / GDB gateway / Logic analyser / DebugLog / NFC canary / ESB /
// Zigbee / etc. — every standalone mode is selected, configured and read back
// through this same generic surface; firmware doesn't expose per-mode commands.

public enum StandaloneMode: UInt8, CaseIterable, Sendable {
    case disabled = 0x00, autoClone = 0x01, readReplay = 0x02, authTrace = 0x03
    case slotCycle = 0x04, dictCheck = 0x05, emulTrace = 0x06, relay = 0x07
    case hf14aTapSniff = 0x08, nfcCanary = 0x09, gdbGateway = 0x0A, u2f = 0x0B
    case usbNet = 0x0C, zigbee = 0x0D, spectrum = 0x0E, esb = 0x0F
    case esbPromisc = 0x10, esbInject = 0x11, esbEnum = 0x12, esbPrx = 0x13
    case zbTx = 0x14, acr122u = 0x15, usbMsc = 0x16

    // Matches firmware's mode_permitted() gate (app_standalone.c): any mode
    // whose standalone_mode_iface_t sets writes_tag or writes_slot. Autoclone
    // and read-replay set writes_tag/writes_slot for real tag/slot writes;
    // gdbGateway sets writes_slot purely to force this same gate, since the
    // gateway can flash arbitrary memory. Missing a mode here doesn't make it
    // unsafe -- it makes standaloneSetMode silently send flags=0 regardless
    // of hostOptedIn, so firmware always answers STATUS_PAR_ERR for it.
    public var needsOptIn: Bool { self == .autoClone || self == .readReplay || self == .gdbGateway }

    public var displayName: String {
        switch self {
        case .disabled: return "Disabled"
        case .autoClone: return "Auto-clone"
        case .readReplay: return "Read & replay"
        case .authTrace: return "Auth trace (reader, mfkey-ready)"
        case .slotCycle: return "Slot cycle"
        case .dictCheck: return "Dictionary check"
        case .emulTrace: return "Emulation trace (mfkey-ready)"
        case .relay: return "BLE relay (two Ultras)"
        case .hf14aTapSniff: return "HF14A tap sniff"
        case .nfcCanary: return "NFC canary"
        case .gdbGateway: return "GDB gateway"
        case .u2f: return "FIDO U2F"
        case .usbNet: return "USB network (CLI over TCP 18888)"
        case .zigbee: return "Zigbee (802.15.4) receive"
        case .spectrum: return "2.4GHz spectrum sweep"
        case .esb: return "ESB sniff (known address)"
        case .esbPromisc: return "ESB sniff (promiscuous)"
        case .esbInject: return "ESB inject"
        case .esbEnum: return "ESB enumerate"
        case .esbPrx: return "ESB receiver emulation"
        case .zbTx: return "Zigbee raw TX"
        case .acr122u: return "ACR122U USB CCID emulation"
        case .usbMsc: return "USB mass storage (results)"
        }
    }
}

public struct StandaloneFDS: Sendable { public let wordsUsed, pagesAvailable: UInt16; public let validRecords, dirtyRecords: UInt8 }

public struct StandaloneModeState: Sendable {
    public let state: UInt8, mode: StandaloneMode, flags: UInt8, fds: StandaloneFDS?
}

public struct RelayDiag: Sendable {
    public let advReports, relayHits: UInt32
    public let bleState, bleRole, subState, cardFound, identityRx, uidLen: UInt8
    public let uid: Data
}

extension Client {
    private func parseModeState(_ d: Data) throws -> StandaloneModeState {
        guard d.count >= 4 else { throw ClientError.badReply }
        let state = d[0]
        guard let mode = StandaloneMode(rawValue: d[1]) else { throw ClientError.badReply }
        let flags = d[2]
        var fds: StandaloneFDS?
        if d.count >= 10 {
            let wu = UInt16(d[4]) | (UInt16(d[5]) << 8)       // little-endian per firmware struct
            let wa = UInt16(d[6]) | (UInt16(d[7]) << 8)
            fds = StandaloneFDS(wordsUsed: wu, pagesAvailable: wa, validRecords: d[8], dirtyRecords: d[9])
        }
        return StandaloneModeState(state: state, mode: mode, flags: flags, fds: fds)
    }

    public func standaloneGetMode() async throws -> StandaloneModeState {
        let r = try await send(.standaloneGetMode, Data(), ok: [Status.success])
        return try parseModeState(r.data)
    }

    public func standaloneSetMode(_ mode: StandaloneMode, hostOptedIn: Bool = false) async throws -> StandaloneModeState {
        let flags: UInt8 = (mode.needsOptIn && hostOptedIn) ? 0x01 : 0x00
        let r = try await send(.standaloneSetMode, Data([mode.rawValue, flags]), ok: [Status.success])
        return try parseModeState(r.data)
    }

    public func standaloneGetConfig(_ mode: StandaloneMode) async throws -> Data {
        let r = try await send(.standaloneGetConfig, Data([mode.rawValue]), ok: [Status.success])
        guard r.data.count >= 2 else { return Data() }
        let len = Int(r.data[1])
        return r.data.suffix(from: 2).prefix(len)
    }

    public func standaloneSetConfig(_ mode: StandaloneMode, _ cfg: Data) async throws {
        _ = try await send(.standaloneSetConfig, Data([mode.rawValue]) + cfg, ok: [Status.success])
    }

    public func standaloneGetResult() async throws -> (total: Int, chunk: Data) {
        let r = try await send(.standaloneGetResult, Data(), timeout: 5, ok: [Status.success])
        guard r.data.count >= 4 else { return (0, Data()) }
        let total = Int(r.data[0]) | (Int(r.data[1]) << 8) | (Int(r.data[2]) << 16) | (Int(r.data[3]) << 24)
        return (total, r.data.suffix(from: 4))
    }

    /// Loops GET_RESULT until the device returns an empty chunk.
    public func standaloneDrainResult() async throws -> Data {
        var out = Data()
        while true {
            let (_, chunk) = try await standaloneGetResult()
            if chunk.isEmpty { break }
            out += chunk
        }
        return out
    }

    public func standaloneClearResult() async throws {
        _ = try await send(.standaloneClearResult, Data(), ok: [Status.success])
    }

    public func standaloneGetResultFor(_ mode: StandaloneMode) async throws -> (total: Int, chunk: Data) {
        let r = try await send(.standaloneGetResultFor, Data([mode.rawValue]), timeout: 5, ok: [Status.success])
        guard r.data.count >= 4 else { return (0, Data()) }
        let total = Int(r.data[0]) | (Int(r.data[1]) << 8) | (Int(r.data[2]) << 16) | (Int(r.data[3]) << 24)
        return (total, r.data.suffix(from: 4))
    }

    public func standaloneDrainResultFor(_ mode: StandaloneMode) async throws -> Data {
        var out = Data()
        while true {
            let (_, chunk) = try await standaloneGetResultFor(mode)
            if chunk.isEmpty { break }
            out += chunk
        }
        return out
    }

    public func standaloneClearResultFor(_ mode: StandaloneMode) async throws {
        _ = try await send(.standaloneClearResultFor, Data([mode.rawValue]), ok: [Status.success])
    }

    public func standaloneTrigger() async throws {
        _ = try await send(.standaloneTrigger, Data(), timeout: 10, ok: [Status.success])
    }

    public func standaloneDisarm() async throws {
        _ = try await send(.standaloneDisarm, Data(), timeout: 10, ok: [Status.success])
    }

    public func standaloneGetSizes() async throws -> [UInt32] {
        let r = try await send(.standaloneGetSizes, Data(), ok: [Status.success])
        guard !r.data.isEmpty else { return [] }
        var out: [UInt32] = []
        for i in stride(from: 0, to: r.data.count - 3, by: 4) {
            out.append(UInt32(r.data[i]) | (UInt32(r.data[i+1]) << 8) | (UInt32(r.data[i+2]) << 16) | (UInt32(r.data[i+3]) << 24))
        }
        return out
    }

    public func standaloneGetAvailable() async throws -> [Bool] {
        let r = try await send(.standaloneGetAvailable, Data(), ok: [Status.success])
        return r.data.map { $0 != 0 }
    }

    /// "key=value" status lines: generic fields first, then the active mode's own.
    public func standaloneGetStatus() async throws -> [(String, String)] {
        let r = try await send(.standaloneGetStatus, Data(), ok: [Status.success])
        guard let text = String(data: r.data, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            guard let eq = line.firstIndex(of: "=") else { return nil }
            return (String(line[line.startIndex..<eq]).trimmingCharacters(in: .whitespaces),
                    String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces))
        }
    }

    public func relayGetDiag() async throws -> RelayDiag {
        let r = try await send(.standaloneRelayDiag, Data(), ok: [Status.success])
        guard r.data.count >= 8 else { throw ClientError.badReply }
        let d = r.data
        func u32(_ o: Int) -> UInt32 { UInt32(d[o]) | (UInt32(d[o+1]) << 8) | (UInt32(d[o+2]) << 16) | (UInt32(d[o+3]) << 24) }
        return RelayDiag(advReports: u32(0), relayHits: u32(4),
                          bleState: d.count > 8 ? d[8] : 0, bleRole: d.count > 9 ? d[9] : 0,
                          subState: d.count > 10 ? d[10] : 0, cardFound: d.count > 11 ? d[11] : 0,
                          identityRx: d.count > 12 ? d[12] : 0, uidLen: d.count > 13 ? d[13] : 0,
                          uid: d.count >= 21 ? d[14..<21] : Data())
    }

    public func standaloneEsbInjectLoad(reset: Bool, frames: [Data]) async throws {
        var payload = Data([reset ? 0 : 1])
        for f in frames { payload += Data([UInt8(f.count)]) + f }
        _ = try await send(.standaloneEsbInjectLoad, payload, ok: [Status.success])
    }
}
