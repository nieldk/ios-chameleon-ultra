import Foundation

public struct LFProtocol: Identifiable, Hashable {
    public let id: UInt16       // tag type
    public let name: String
    public let length: Int      // emu and clone payload
    public let scan, write, set, get: Cmd?

    public var isText: Bool { id == 150 }   // PAC: 8 ASCII chars

    public func parse(_ input: String) -> Data? {
        let d = isText ? Data(input.utf8) : Data(hex: input)
        return d?.count == length ? d : nil
    }

    // a 13-byte ID on the EM410x page is Electra
    public func variant(for input: String) -> LFProtocol {
        guard id == 100, Data(hex: input)?.count == 13 else { return self }
        return Self.of(104) ?? self
    }

    public func format(_ d: Data) -> String {
        isText ? String(decoding: d, as: UTF8.self) : d.hex
    }

    public static let all: [LFProtocol] = [
        .init(id: 100, name: "EM410x", length: 5, scan: .em410xScan, write: .em410xWrite, set: .em410xSetEmuID, get: .em410xGetEmuID),
        .init(id: 104, name: "EM410x Electra", length: 13, scan: nil, write: .electraWrite, set: .em410xSetEmuID, get: .em410xGetEmuID),
        .init(id: 200, name: "HID Prox", length: 13, scan: .hidProxScan, write: .hidProxWrite, set: .hidProxSetEmuID, get: .hidProxGetEmuID),
        .init(id: 201, name: "ioProx", length: 16, scan: .ioProxScan, write: .ioProxWrite, set: .ioProxSetEmuID, get: .ioProxGetEmuID),
        .init(id: 170, name: "Viking", length: 4, scan: .vikingScan, write: .vikingWrite, set: .vikingSetEmuID, get: .vikingGetEmuID),
        .init(id: 150, name: "PAC/Stanley", length: 8, scan: .pacScan, write: .pacWrite, set: .pacSetEmuID, get: .pacGetEmuID),
        .init(id: 180, name: "Jablotron", length: 5, scan: .jablotronScan, write: .jablotronWrite, set: .jablotronSetEmuID, get: .jablotronGetEmuID),
        .init(id: 105, name: "FDX-B", length: 13, scan: .fdxbScan, write: .fdxbWrite, set: .fdxbSetEmuID, get: .fdxbGetEmuID),
        .init(id: 310, name: "IDTECK", length: 8, scan: nil, write: .idteckWrite, set: .idteckSetEmuID, get: .idteckGetEmuID),
        .init(id: 311, name: "Indala", length: 8, scan: .indalaScan, write: .indalaWrite, set: .indalaSetEmuID, get: .indalaGetEmuID),
        .init(id: 203, name: "Paradox", length: 6, scan: .paradoxScan, write: .paradoxWrite, set: .paradoxSetEmuID, get: .paradoxGetEmuID),
        .init(id: 202, name: "Pyramid", length: 16, scan: .pyramidScan, write: nil, set: nil, get: nil),
    ]

    // EM410x widths share one protocol
    public static func of(_ type: UInt16) -> LFProtocol? {
        all.first { $0.id == ((101...103).contains(type) ? 100 : type) }
    }
}

// HID payload: format[1] fc[4] cn_hi[1] cn_lo[4] il[1] oem[2]
public struct HIDProx: Equatable {
    public var format: UInt8
    public var fc: UInt32
    public var cn: UInt64

    public init(format: UInt8, fc: UInt32, cn: UInt64) {
        (self.format, self.fc, self.cn) = (format, fc, cn)
    }

    public init?(_ data: Data) {
        let d = [UInt8](data)
        guard d.count >= 13 else { return nil }
        format = d[0]
        fc = d[1..<5].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        cn = d[5..<10].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    }

    public var payload: Data {
        var d: [UInt8] = [format] + be32(fc) + [UInt8(truncatingIfNeeded: cn >> 32)]
        d += be32(UInt32(truncatingIfNeeded: cn))
        d += [0, 0, 0]
        return Data(d)
    }
}

/// Card-data struct shared by ioprox_compose_id/ioprox_decode_raw's response:
/// ">BBH8sBBBB" -- ver(1) fc(1) cn(2 BE) raw8(8) padding(4).
public struct IOProxCard: Equatable {
    public let version, fc: UInt8
    public let cn: UInt16
    public let raw8: Data

    public init?(_ data: Data) {
        let d = [UInt8](data)
        guard d.count >= 12 else { return nil }
        version = d[0]; fc = d[1]
        cn = (UInt16(d[2]) << 8) | UInt16(d[3])
        raw8 = Data(d[4..<12])
    }
}

public struct EM4x05: Equatable {
    public let config, uid, uidHi: UInt32
    public let is4x69: Bool
}

func be32(_ v: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v >> $0) } }
func rd32<C: Collection>(_ b: C) -> UInt32 where C.Element == UInt8 { b.reduce(0) { $0 << 8 | UInt32($1) } }

@MainActor
public extension Client {
    // new key 00000000, then known old keys (chameleon_cmd.py)
    static var t55Keys: Data { Data(hex: "00000000202066665124364819920427")! }

    func scanLF(_ p: LFProtocol) async throws -> Data {
        guard let cmd = p.scan else { throw ClientError.status(0x69) }
        try await setReaderMode(true)
        let arg = cmd == .hidProxScan ? Data([0]) : Data()
        let d = try await send(cmd, arg, timeout: 8, ok: [Status.lfOK]).data
        // EM410x and FDX-B replies start with the tag type
        let body = cmd == .em410xScan || cmd == .fdxbScan ? Data(d.dropFirst(2)) : d
        guard !body.isEmpty else { throw ClientError.badReply }
        return Data(body.prefix(cmd == .em410xScan ? body.count : p.length))
    }

    func searchLF() async throws -> (type: UInt16, id: Data) {
        try await setReaderMode(true)
        let d = [UInt8](try await send(.lfSearch, timeout: 20, ok: [Status.lfOK]).data)
        guard d.count > 2 else { throw ClientError.badReply }
        return (UInt16(d[0]) << 8 | UInt16(d[1]), Data(d.dropFirst(2)))
    }

    func clone(_ p: LFProtocol, _ id: Data) async throws {
        guard let cmd = p.write, id.count == p.length else { throw ClientError.status(0x60) }
        try await setReaderMode(true)
        _ = try await send(cmd, id + Self.t55Keys, timeout: 15, ok: [Status.lfOK])
    }

    func emuID(_ p: LFProtocol) async throws -> Data {
        guard let cmd = p.get else { throw ClientError.status(0x69) }
        var d = try await send(cmd).data
        if cmd == .em410xGetEmuID, d.count == 7 || d.count == 15 { d = Data(d.dropFirst(2)) }
        return Data(d.prefix(p.length))
    }

    func setEmuID(_ p: LFProtocol, _ id: Data) async throws {
        guard let cmd = p.set, id.count == p.length else { throw ClientError.status(0x60) }
        _ = try await send(cmd, id)
        try await saveSlots()
    }

    // returns 16 bytes: the ioProx emu/clone payload
    func composeIoProx(version: UInt8, fc: UInt8, cn: UInt16) async throws -> Data {
        try await send(.ioProxCompose, Data([version, fc] + be16(cn))).data.prefix(16)
    }

    /// ioProx compose/decode both return the same 16-byte card-data struct
    /// (chameleon_cmd.py: ">BBH8sBBBB" -- ver, fc, cn BE16, raw8, 4 bytes
    /// padding); this parses it into fields for display.
    func ioProxCard(version: UInt8, fc: UInt8, cn: UInt16) async throws -> IOProxCard {
        let d = try await composeIoProx(version: version, fc: fc, cn: cn)
        guard let card = IOProxCard(d) else { throw ClientError.badReply }
        return card
    }

    /// Decodes 8 raw ioProx card bytes (as scanned) into version/FC/CN via the
    /// firmware's own decoder -- matches chameleon_cmd.py's ioprox_decode_raw.
    func ioProxDecodeRaw(_ raw8: Data) async throws -> IOProxCard {
        guard raw8.count == 8 else { throw ClientError.badReply }
        let d = try await send(.ioProxDecodeRaw, raw8).data
        guard let card = IOProxCard(d) else { throw ClientError.badReply }
        return card
    }

    /// Raw LF-coil ADC sample while the field is on -- a diagnostic/debug
    /// read, not a tag protocol; useful for eyeballing an unknown LF signal.
    func adcGenericRead() async throws -> Data {
        try await send(.adcGenericRead, Data(), ok: [Status.lfOK]).data
    }

    func em4x05(password: UInt32) async throws -> EM4x05 {
        try await setReaderMode(true)
        let d = [UInt8](try await send(.em4x05Scan, Data(be32(password)), timeout: 8, ok: [Status.lfOK]).data)
        guard d.count >= 13 else { throw ClientError.badReply }
        return EM4x05(config: rd32(d[0..<4]), uid: rd32(d[4..<8]), uidHi: rd32(d[8..<12]), is4x69: d[12] != 0)
    }

    // MARK: T55xx

    func t55Write(block: UInt8, word: UInt32, password: UInt32? = nil, page1: Bool = false) async throws {
        try await setReaderMode(true)
        var d: [UInt8] = [block] + be32(word) + [password == nil ? 0 : 1]
        d += be32(password ?? 0) + [page1 ? 1 : 0, 0]
        _ = try await send(.t55Write, Data(d), timeout: 15, ok: [Status.lfOK])
    }

    // demodulated bits as a 0/1 string
    func t55Read(block: UInt8, rfN: UInt8, password: UInt32? = nil, page1: Bool = false,
                 biphase: Bool = false) async throws -> String {
        try await setReaderMode(true)
        var d: [UInt8] = [block, page1 ? 1 : 0, password == nil ? 0 : 1] + be32(password ?? 0)
        d += [rfN, 0, biphase ? 1 : 0, 1] + be16(320) + [0]
        let r = [UInt8](try await send(.t55Read, Data(d), timeout: 15, ok: [Status.lfOK]).data)
        guard r.count >= 2 else { throw ClientError.badReply }
        let n = min(Int(r[0]) << 8 | Int(r[1]), (r.count - 2) * 8)
        return String((0..<n).map { r[2 + $0 / 8] >> (7 - $0 % 8) & 1 == 1 ? "1" : "0" })
    }

    // block 0 gets the default config, 1-7 are zeroed
    func t55Wipe(password: UInt32? = nil, q5: Bool = false) async throws {
        try await t55Write(block: 0, word: q5 ? 0x6001F004 : 0x000880E0, password: password)
        for b in 1...7 { try await t55Write(block: UInt8(b), word: 0) }
    }

    // MARK: Hitag2

    // key: 4 byte password or 6 byte crypto key; nrar: 8 bytes
    func hitag2Read(_ cmd: Cmd, _ key: Data) async throws -> [Data] {
        try await setReaderMode(true)
        let d = try await send(cmd, key, timeout: cmd == .hitag2Crack ? 30 : 12, ok: [Status.lfOK]).data
        return try hitag2Pages(d)
    }

    func hitag2Emu() async throws -> [Data] {
        try hitag2Pages(try await send(.hitag2GetEmu).data)
    }

    private func hitag2Pages(_ d: Data) throws -> [Data] {
        let b = [UInt8](d)
        guard b.count >= 32 else { throw ClientError.badReply }
        return (0..<8).map { Data(b[($0 * 4)..<($0 * 4 + 4)]) }
    }

    func setHitag2Emu(_ pages: Data) async throws {
        guard pages.count == 32 else { throw ClientError.status(0x60) }
        _ = try await send(.hitag2SetEmu, pages)
        try await saveSlots()
    }

    func hitag2Nonces() async throws -> [Data] {
        let d = [UInt8](try await send(.hitag2GetNonces).data)
        guard let n = d.first, d.count >= 1 + Int(n) * 8 else { throw ClientError.badReply }
        return (0..<Int(n)).map { Data(d[(1 + $0 * 8)..<(9 + $0 * 8)]) }
    }

    func clearHitag2Nonces() async throws { _ = try await send(.hitag2ClearNonces) }

    func hitag2GenNonces(key: Data, count: UInt8) async throws -> Int {
        guard key.count == 6 else { throw ClientError.status(0x60) }
        try await setReaderMode(true)
        let r = try await send(.hitag2GenNonces, key + Data([count]), timeout: 30,
                               ok: [Status.lfOK, Status.success])
        return Int(r.data.first ?? 0)
    }

    // edge intervals after the reader command (diagnostic)
    func hitag2RawCapture(bothEdges: Bool) async throws -> [UInt8] {
        try await setReaderMode(true)
        let d = [UInt8](try await send(.hitag2Raw, Data([bothEdges ? 1 : 0]), timeout: 8,
                                       ok: [Status.lfOK, Status.success]).data)
        guard d.count >= 6, d.count >= 6 + Int(d[5]) else { throw ClientError.badReply }
        return Array(d[6..<(6 + Int(d[5]))])
    }
}
