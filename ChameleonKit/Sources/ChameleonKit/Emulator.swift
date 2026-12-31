import Foundation

public struct MF1Config: Equatable {
    public var detection = false, gen1a = false, gen2 = false, blockAntiColl = false
    public var writeMode: UInt8 = 0, prng: UInt8 = 0
    public var fieldOffReset = false
    public init() {}
}

public struct MFUConfig: Equatable {
    public var detection = false, uidMagic = false
    public var writeMode: UInt8 = 0
    public init() {}
}

public struct AntiColl: Equatable {
    public var uid = Data(), atqa = Data(), ats = Data()
    public var sak: UInt8 = 0
    public init() {}
}

public struct MF1Auth: Equatable, Hashable {
    public let block: UInt8
    public let keyB, nested: Bool
    public let uid, nt, nr, ar: Data
}

public let writeModes = ["Normal", "Denied", "Deceive", "Shadow", "Shadow request"]

public func mf1Blocks(_ type: UInt16) -> Int {
    switch type {
    case 1000: return 20
    case 1001: return 64
    case 1002, 1004: return 128
    case 1003, 1005: return 256
    default: return 0
    }
}

// MARK: MIFARE Classic sector layout
// Sectors 0-31 hold 4 blocks each; 4K-only sectors 32-39 hold 16 blocks each.
// Valid for every type mf1Blocks() recognizes, since only the 4K sizes (256 blocks) reach block 128+.

public func mf1SectorCount(_ type: UInt16) -> Int {
    switch type {
    case 1000: return 5
    case 1001: return 16
    case 1002, 1004: return 32
    case 1003, 1005: return 40
    default: return 0
    }
}

public func mf1SectorFirstBlock(_ sector: Int) -> Int { sector < 32 ? sector * 4 : 128 + (sector - 32) * 16 }
public func mf1SectorBlockCount(_ sector: Int) -> Int { sector < 32 ? 4 : 16 }
public func mf1SectorOf(block: Int) -> Int { block < 128 ? block / 4 : 32 + (block - 128) / 16 }

@MainActor
public extension Client {
    private func flag(_ cmd: Cmd, _ v: Bool) async throws {
        _ = try await send(cmd, Data([v ? 1 : 0]))
    }

    private func u32(_ cmd: Cmd) async throws -> Int {
        let d = [UInt8](try await send(cmd).data)
        guard d.count >= 4 else { throw ClientError.badReply }
        return Int(rd32(d[0..<4]))
    }

    // MARK: anti-collision

    func antiColl() async throws -> AntiColl {
        let d = [UInt8](try await send(.getAntiColl).data)
        var a = AntiColl()
        guard let n = d.first.map(Int.init), d.count >= n + 5 else { return a }
        a.uid = Data(d[1..<(1 + n)])
        a.atqa = Data(d[(1 + n)..<(3 + n)])
        a.sak = d[3 + n]
        a.ats = Data(d[(5 + n)...].prefix(Int(d[4 + n])))
        return a
    }

    func setAntiColl(_ a: AntiColl) async throws {
        guard [4, 7, 10].contains(a.uid.count), a.atqa.count == 2, a.ats.count < 255
        else { throw ClientError.status(0x60) }
        var d: [UInt8] = [UInt8(a.uid.count)]
        d += a.uid
        d += a.atqa
        d += [a.sak, UInt8(a.ats.count)]
        d += a.ats
        _ = try await send(.setAntiColl, Data(d))
        try await saveSlots()
    }

    // MARK: MIFARE Classic

    func mf1Config() async throws -> MF1Config {
        let d = [UInt8](try await send(.mf1GetConfig).data)
        guard d.count >= 5 else { throw ClientError.badReply }
        var c = MF1Config()
        (c.detection, c.gen1a, c.gen2, c.blockAntiColl) = (d[0] != 0, d[1] != 0, d[2] != 0, d[3] != 0)
        c.writeMode = d[4]
        c.prng = try await send(.mf1GetPrng).data.first ?? 0
        c.fieldOffReset = (try await send(.mf1GetFieldOffReset).data.first ?? 0) != 0
        return c
    }

    func apply(_ n: MF1Config, over o: MF1Config) async throws {
        if n.detection != o.detection { try await flag(.mf1SetDetection, n.detection) }
        if n.gen1a != o.gen1a { try await flag(.mf1SetGen1a, n.gen1a) }
        if n.gen2 != o.gen2 { try await flag(.mf1SetGen2, n.gen2) }
        if n.blockAntiColl != o.blockAntiColl { try await flag(.mf1SetBlockAntiColl, n.blockAntiColl) }
        if n.writeMode != o.writeMode { _ = try await send(.mf1SetWriteMode, Data([n.writeMode])) }
        if n.prng != o.prng { _ = try await send(.mf1SetPrng, Data([n.prng])) }
        if n.fieldOffReset != o.fieldOffReset { try await flag(.mf1SetFieldOffReset, n.fieldOffReset) }
        try await saveSlots()
    }

    func mf1Read(count: Int) async throws -> [Data] {
        var out: [Data] = []
        while out.count < count {
            let n = min(16, count - out.count)
            let d = [UInt8](try await send(.mf1ReadBlock, Data([UInt8(out.count), UInt8(n)])).data)
            guard d.count >= n * 16 else { throw ClientError.badReply }
            out += (0..<n).map { Data(d[($0 * 16)..<($0 * 16 + 16)]) }
        }
        return out
    }

    func mf1Write(block: Int, _ data: Data) async throws {
        guard data.count == 16 else { throw ClientError.status(0x60) }
        _ = try await send(.mf1WriteBlock, Data([UInt8(block)]) + data)
        try await saveSlots()
    }

    /// Writes a full set of emulator-memory blocks (e.g. a cloned card dump) in one pass,
    /// saving the slot config once at the end instead of after every block.
    func mf1WriteDump(_ blocks: [Data]) async throws {
        for (i, d) in blocks.enumerated() {
            guard d.count == 16 else { throw ClientError.status(0x60) }
            _ = try await send(.mf1WriteBlock, Data([UInt8(i)]) + d)
        }
        try await saveSlots()
    }

    // 18 bytes per entry, paged by index
    func mf1DetectionLog() async throws -> [MF1Auth] {
        let count = try await u32(.mf1DetectionCount)
        var out: [MF1Auth] = []
        while out.count < count {
            let d = [UInt8](try await send(.mf1DetectionLog, Data(be32(UInt32(out.count)))).data)
            guard d.count >= 18 else { break }
            for i in stride(from: 0, through: d.count - 18, by: 18) {
                out.append(MF1Auth(block: d[i], keyB: d[i + 1] & 1 != 0, nested: d[i + 1] & 2 != 0,
                                   uid: Data(d[(i + 2)..<(i + 6)]), nt: Data(d[(i + 6)..<(i + 10)]),
                                   nr: Data(d[(i + 10)..<(i + 14)]), ar: Data(d[(i + 14)..<(i + 18)])))
            }
        }
        return out
    }

    // MARK: Ultralight / NTAG

    func mfuConfig() async throws -> MFUConfig {
        let d = [UInt8](try await send(.mfuGetConfig).data)
        guard d.count >= 3 else { throw ClientError.badReply }
        var c = MFUConfig()
        (c.detection, c.uidMagic, c.writeMode) = (d[0] != 0, d[1] != 0, d[2])
        return c
    }

    func apply(_ n: MFUConfig, over o: MFUConfig) async throws {
        if n.detection != o.detection { try await flag(.mfuSetDetection, n.detection) }
        if n.uidMagic != o.uidMagic { try await flag(.mfuSetUidMagic, n.uidMagic) }
        if n.writeMode != o.writeMode { _ = try await send(.mfuSetWriteMode, Data([n.writeMode])) }
        try await saveSlots()
    }

    func mfuPages() async throws -> [Data] {
        let count = Int(try await send(.mfuPageCount).data.first ?? 0)
        var out: [Data] = []
        while out.count < count {
            let n = min(32, count - out.count)
            let d = [UInt8](try await send(.mfuReadPage, Data([UInt8(out.count), UInt8(n)])).data)
            guard d.count >= n * 4 else { throw ClientError.badReply }
            out += (0..<n).map { Data(d[($0 * 4)..<($0 * 4 + 4)]) }
        }
        return out
    }

    func mfuWrite(page: Int, _ data: Data) async throws {
        guard data.count == 4 else { throw ClientError.status(0x60) }
        _ = try await send(.mfuWritePage, Data([UInt8(page), 1]) + data)
        try await saveSlots()
    }

    func mfuVersion() async throws -> Data { try await send(.mfuGetVersion).data }
    func mfuSignature() async throws -> Data { try await send(.mfuGetSignature).data }

    func setMfuVersion(_ d: Data) async throws {
        guard d.count == 8 else { throw ClientError.status(0x60) }
        _ = try await send(.mfuSetVersion, d)
        try await saveSlots()
    }

    func setMfuSignature(_ d: Data) async throws {
        guard d.count == 32 else { throw ClientError.status(0x60) }
        _ = try await send(.mfuSetSignature, d)
        try await saveSlots()
    }

    func mfuCounter(_ index: UInt8) async throws -> (value: Int, tearing: Bool) {
        let d = [UInt8](try await send(.mfuGetCounter, Data([index])).data)
        guard d.count >= 4 else { throw ClientError.badReply }
        return (Int(d[2]) << 16 | Int(d[1]) << 8 | Int(d[0]), d[3] != 0xBD)
    }

    func setMfuCounter(_ index: UInt8, value: Int, resetTearing: Bool) async throws {
        _ = try await send(.mfuSetCounter, Data([index | (resetTearing ? 0x80 : 0),
                                                 UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF),
                                                 UInt8(value >> 16 & 0xFF)]))
        try await saveSlots()
    }

    // returns the old count
    func mfuResetAuthCount() async throws -> Int {
        Int(try await send(.mfuResetAuth).data.first ?? 0)
    }

    func mfuPasswordLog() async throws -> [Data] {
        let count = try await u32(.mfuDetectionCount)
        var out: [Data] = []
        while out.count < count {
            let d = [UInt8](try await send(.mfuDetectionLog, Data(be32(UInt32(out.count)))).data)
            guard d.count >= 4 else { break }
            for i in stride(from: 0, through: d.count - 4, by: 4) { out.append(Data(d[i..<(i + 4)])) }
        }
        return out
    }
}
