import Foundation

// MARK: - HF14B / ST25TB / ST25TA / EMRTD (passport) / DESFire
// Encodings verified against nieldk/ChameleonUltra software/script/chameleon_cmd.py.

public struct ST25TBScan: Sendable {
    public let uid: Data, chipId: UInt8, known: Bool, total: UInt8, blocks: [Data]
}

public struct HF14BCtsDump: Sendable {
    public let pc: UInt8, fc: UInt8, uid: Data, blocks: [Data]
}

public struct EmrtdBacResult: Sendable {
    public let atqb: Data, result: UInt8
    public let selectAidSw, getChallengeSw, extAuthSw: Data
    public let rndIc, kIcc: Data
}

public struct EmrtdPaceResult: Sendable {
    public let atqb: Data, result: UInt8, mseSetAtSw: Data, gaSw: [Data]
    public let ksEnc, ksMac: Data
}

public struct ST25TAInfo: Sendable {
    public let ndefSize: UInt16, cc: Data, pwdRead: Data, pwdWrite: Data
}

public struct DesfireInfo: Sendable {
    public let uid: Data, numApps: UInt8, numFiles: UInt8
    public let poolUsed, poolSize, credSize: UInt16
    public let maxApps, maxKeys, maxFiles, piccAuthCommand: UInt8
}

public struct DesfireStats: Sendable {
    public let framesRx, framesTx, engineErrors, maxHandlerUs, entropyStarvations: UInt16
    public var activationRequests, atqaTx, fdtTimeouts, maxResetUs: UInt16?
}

public enum DesfireAuthAlgorithm: String, CaseIterable, Sendable { case tdea2 = "2tdea", tdea3 = "3tdea", aes }

extension Client {
    public func st25tbScan() async throws -> ST25TBScan {
        let r = try await send(.st25tbScan, Data(), timeout: 15, ok: [Status.hfOK])
        guard r.data.count >= 11 else { throw ClientError.badReply }
        let uid = r.data[0..<8], chipId = r.data[8], known = r.data[9] != 0, total = r.data[10]
        var blocks: [Data] = []; var o = 11
        while o + 4 <= r.data.count { blocks.append(r.data[o..<(o+4)]); o += 4 }
        return ST25TBScan(uid: Data(uid), chipId: chipId, known: known, total: total, blocks: blocks)
    }

    public func hf14bCtsDump() async throws -> HF14BCtsDump {
        let r = try await send(.hf14bCtsDump, Data(), timeout: 15, ok: [Status.hfOK])
        guard r.data.count >= 7 else { throw ClientError.badReply }
        let pc = r.data[0], fc = r.data[1], count = Int(r.data[6])
        let uid = r.data[2..<6]
        var blocks: [Data] = []
        for i in 0..<count {
            let o = 7 + i * 2
            guard o + 2 <= r.data.count else { break }
            blocks.append(r.data[o..<(o+2)])
        }
        return HF14BCtsDump(pc: pc, fc: fc, uid: Data(uid), blocks: blocks)
    }

    public func hf14b4ReaderApdu(_ apdus: [Data]) async throws -> (atqb: Data, responses: [Data]) {
        var payload = Data([UInt8(apdus.count)])
        for a in apdus { payload += Data([UInt8(a.count)]) + a }
        let r = try await send(.hf14b4ReaderApdu, payload, timeout: 10, ok: [Status.hfOK])
        guard r.data.count >= 2 else { throw ClientError.badReply }
        let atqblen = Int(r.data[0]); let atqb = r.data[1..<(1+atqblen)]
        var o = 1 + atqblen
        let numDone = Int(r.data[o]); o += 1
        var responses: [Data] = []
        for _ in 0..<numDone {
            guard o + 2 <= r.data.count else { break }
            let rlen = Int(r.data[o]) | (Int(r.data[o+1]) << 8) // little-endian, as firmware packs it
            o += 2
            responses.append(r.data[o..<(o+rlen)]); o += rlen
        }
        return (Data(atqb), responses)
    }

    /// ICAO 9303 Basic Access Control, one round-trip. kenc/kmac 16B, rndIfd 8B, kIfd 16B.
    public func hf14b4EmrtdBac(kenc: Data, kmac: Data, rndIfd: Data, kIfd: Data) async throws -> EmrtdBacResult {
        guard kenc.count == 16, kmac.count == 16, rndIfd.count == 8, kIfd.count == 16 else { throw ClientError.badReply }
        let payload = kenc + kmac + rndIfd + kIfd
        let r = try await send(.hf14b4EmrtdBac, payload, timeout: 10, ok: [Status.hfOK])
        guard r.data.count >= 1 else { throw ClientError.badReply }
        let atqblen = Int(r.data[0]); var o = 1 + atqblen
        guard r.data.count >= o + 1 + 2 + 2 + 2 + 8 + 16 else { throw ClientError.badReply }
        let atqb = r.data[1..<(1+atqblen)]
        let result = r.data[o]; o += 1
        let selSw = r.data[o..<(o+2)]; o += 2
        let chalSw = r.data[o..<(o+2)]; o += 2
        let authSw = r.data[o..<(o+2)]; o += 2
        let rndIc = r.data[o..<(o+8)]; o += 8
        let kIcc = r.data[o..<(o+16)]
        return EmrtdBacResult(atqb: Data(atqb), result: result, selectAidSw: Data(selSw), getChallengeSw: Data(chalSw), extAuthSw: Data(authSw), rndIc: Data(rndIc), kIcc: Data(kIcc))
    }

    /// ICAO 9303 PACE. kpi is 16/24/32 bytes (AES-128/192/256); oid <=20 bytes.
    public func hf14b4EmrtdPace(kpi: Data, oid: Data, passwordRef: UInt8, hasParam: Bool = false, paramId: UInt8 = 0, keep: Bool = false) async throws -> EmrtdPaceResult {
        let keylen = kpi.count
        guard [16, 24, 32].contains(keylen), oid.count <= 20 else { throw ClientError.badReply }
        var payload = kpi.prefix(16) + Data([passwordRef, hasParam ? 1 : 0, paramId, UInt8(oid.count)])
        payload += oid + Data([keep ? 1 : 0]) + kpi.dropFirst(16)
        let r = try await send(.hf14b4EmrtdPace, payload, timeout: 30, ok: [Status.hfOK])
        guard r.data.count >= 1 else { throw ClientError.badReply }
        let atqblen = Int(r.data[0]); var o = 1 + atqblen
        guard r.data.count >= o + 1 + 2 + 8 + 2 * keylen else { throw ClientError.badReply }
        let atqb = r.data[1..<(1+atqblen)]
        let result = r.data[o]; o += 1
        let mseSw = r.data[o..<(o+2)]; o += 2
        var gaSw: [Data] = []
        for i in 0..<4 { gaSw.append(r.data[(o+2*i)..<(o+2*i+2)]) }
        o += 8
        let ksEnc = r.data[o..<(o+keylen)]; o += keylen
        let ksMac = r.data[o..<(o+keylen)]
        return EmrtdPaceResult(atqb: Data(atqb), result: result, mseSetAtSw: Data(mseSw), gaSw: gaSw, ksEnc: Data(ksEnc), ksMac: Data(ksMac))
    }

    /// Secure-messaging-wrapped file ops once BAC/PACE session keys are set. op 2=select+read(file_id,offset,length), 3=read(offset,length) continuation.
    public func hf14b4EmrtdSm(op: UInt8, fileId: UInt16 = 0, offset: UInt16 = 0, length: UInt16 = 0) async throws -> (ok: Bool, sw: UInt16, data: Data) {
        var payload = Data([op])
        if op == 2 { payload += Data(be16(fileId)) + Data(be16(offset)) + Data(be16(length)) }
        else if op == 3 { payload += Data(be16(offset)) + Data(be16(length)) }
        let r = try await send(.hf14b4EmrtdSm, payload, timeout: 15, ok: [Status.hfOK])
        guard r.data.count >= 3 else { throw ClientError.badReply }
        let sw = (UInt16(r.data[1]) << 8) | UInt16(r.data[2])
        return (r.data[0] == 1, sw, r.data.suffix(from: 3))
    }

    // MARK: ST25TA (Type 4A NFC Forum tag)

    public func st25taGetInfo() async throws -> ST25TAInfo {
        let r = try await send(.st25taGetInfo, Data(), ok: [Status.success])
        guard r.data.count >= 49 else { throw ClientError.badReply }
        return ST25TAInfo(ndefSize: (UInt16(r.data[0]) << 8) | UInt16(r.data[1]), cc: r.data[2..<17], pwdRead: r.data[17..<33], pwdWrite: r.data[33..<49])
    }

    private static let st25taChunk = 240

    public func st25taReadNdef(offset: Int, length: Int) async throws -> Data {
        var out = Data(); var off = offset, remaining = length
        while remaining > 0 {
            let n = min(remaining, Self.st25taChunk)
            let r = try await send(.st25taReadNdef, Data(be16(UInt16(off))) + Data([UInt8(n)]), ok: [Status.success])
            out += r.data
            off += n; remaining -= n
        }
        return out
    }

    public func st25taWriteNdef(offset: Int, data: Data) async throws {
        var off = offset, i = data.startIndex
        while i < data.endIndex {
            let end = data.index(i, offsetBy: min(Self.st25taChunk, data.distance(from: i, to: data.endIndex)))
            _ = try await send(.st25taWriteNdef, Data(be16(UInt16(off))) + data[i..<end], ok: [Status.success])
            off += data.distance(from: i, to: end); i = end
        }
    }

    public func st25taSetConfig(ndefSize: UInt16, readAccess: UInt8, writeAccess: UInt8, pwdRead: Data, pwdWrite: Data) async throws {
        let payload = Data(be16(ndefSize)) + Data([readAccess, writeAccess]) + pwdRead + pwdWrite
        _ = try await send(.st25taSetConfig, payload, ok: [Status.success])
    }

    // MARK: MIFARE Plus SL3 personalization (Ultra-only -- firmware guards this
    // behind PROJECT_DESFIRE_EMULATION since it shares the DESFire crypto
    // module; use Client.DeviceInfo.isUltra to gate the UI).

    /// level: MFPLUS_LEVEL_SL0/SL1/SL3 (0/1/3). blockMax: 256 (2K) or 1024 (4K).
    public func mfplusGetInfo() async throws -> (level: UInt8, blockMax: UInt16) {
        let r = try await send(.mfplusGetInfo, Data(), ok: [Status.success])
        guard r.data.count >= 3 else { throw ClientError.badReply }
        // Little-endian here, unlike most of this codebase's be16 wire fields --
        // verified against cmd_processor_mfplus_get_info in app_cmd.c, which
        // packs out[1]=low-byte, out[2]=high-byte of block_max directly.
        let blockMax = UInt16(r.data[1]) | (UInt16(r.data[2]) << 8)
        return (r.data[0], blockMax)
    }

    /// Key number: "master"/"config"/"l3switch" for the three mandatory admin
    /// keys (CardMasterKey/CardConfigKey/L3SwitchKey), "<sector>:a"/"<sector>:b"
    /// for a per-sector key, or a raw 4 hex digit key number (0x40xx / 0x90xx)
    /// -- same mnemonic scheme as the CLI, ground-truthed against
    /// nfc_tag_mfplus_write_perso's addr_hi/addr_lo switch in nfc_mfplus.c.
    public static func mfplusKeyNumber(_ addr: String) -> UInt16? {
        let a = addr.trimmingCharacters(in: .whitespaces).lowercased()
        if a == "master" { return 0x9000 }
        if a == "config" { return 0x9001 }
        if a == "l3switch" { return 0x9003 }
        if a.contains(":") {
            let parts = a.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let sector = UInt16(parts[0]), sector < 40,
                  parts[1] == "a" || parts[1] == "b" else { return nil }
            return 0x4000 + sector * 2 + (parts[1] == "b" ? 1 : 0)
        }
        guard a.count == 4, let v = UInt16(a, radix: 16) else { return nil }
        return v
    }

    /// Writes one sector key or admin key while the card is still SL0
    /// (factory/pre-perso state). `keyNumber` from mfplusKeyNumber(_:).
    @discardableResult
    public func mfplusWritePerso(keyNumber: UInt16, key16: Data) async throws -> UInt8 {
        guard key16.count == 16 else { throw ClientError.badReply }
        let d = Data([UInt8(keyNumber >> 8), UInt8(keyNumber & 0xFF)]) + key16
        let r = try await send(.mfplusWritePerso, d, ok: [Status.success])
        return r.data.first ?? 0
    }

    /// Switches SL0 -> SL3 once the three mandatory admin keys have all been
    /// written via mfplusWritePerso. No payload.
    @discardableResult
    public func mfplusCommitPerso() async throws -> UInt8 {
        let r = try await send(.mfplusCommitPerso, Data(), ok: [Status.success])
        return r.data.first ?? 0
    }

    // MARK: ST25TB emulation image (used by the slot system, 77 bytes)

    public static let st25tbImageSize = 77

    public func st25tbGetEmuData() async throws -> Data {
        try await send(.st25tbGetEmuData, Data(), ok: [Status.success, Status.hfOK]).data
    }

    public func st25tbSetEmuData(_ image: Data) async throws {
        guard image.count == Self.st25tbImageSize else { throw ClientError.badReply }
        _ = try await send(.st25tbSetEmuData, image, ok: [Status.success, Status.hfOK])
    }

    /// Scans a real ST25TB card and loads it into the current slot for
    /// emulation in one step: GET_ACTIVE_SLOT, ST25TB_SCAN, SET_SLOT_TAG_TYPE
    /// + SET_SLOT_DATA_DEFAULT + SET_SLOT_ENABLE (all three via the existing
    /// Client.initSlot), then ST25TB_SET_EMU_DATA. Ported from
    /// ChameleonBle::st25tbLoadToSlot/stLoadStep -- that's a 5-step signal
    /// chain only because of Qt's async BLE round trips; the steps and their
    /// data dependencies are identical here, just sequential awaits.
    ///
    /// Requires a known product code and all 17 blocks (matches the
    /// Sailfish check) -- an unknown/partial scan throws rather than loading
    /// a card the firmware can't emulate correctly.
    @discardableResult
    public func st25tbLoadToSlot() async throws -> (slot: Int, uid: Data, chipId: UInt8) {
        let slot = try await activeSlot()
        let scan = try await st25tbScan()
        guard scan.known, scan.blocks.count == 17 else { throw ClientError.badReply }
        // Image byte order: UID reversed from the scan reply's wire order,
        // then the 17 blocks as scanned, then chip ID last -- verified
        // against ChameleonBle::stLoadStep's own byte-by-byte image build.
        var image = Data(scan.uid.reversed())
        for b in scan.blocks { image += b }
        image.append(scan.chipId)
        try await initSlot(slot, .hf, type: 4000) // ST25TB512-AT
        try await st25tbSetEmuData(image)
        return (slot, scan.uid, scan.chipId)
    }

    // MARK: DESFire (reader-mode auth + emulated-credential blob)

    private static let desfireChunk = 1024

    public func desfireSetCredential(_ blob: Data, progress: ((Int, Int) -> Void)? = nil) async throws {
        let total = blob.count
        guard total > 0, total <= 0xFFFF, blob.first == 0x60 else { throw ClientError.badReply }
        var sent = 0
        while sent < total {
            let n = min(Self.desfireChunk, total - sent)
            let chunk = blob[blob.index(blob.startIndex, offsetBy: sent)..<blob.index(blob.startIndex, offsetBy: sent + n)]
            let payload = Data(be16(UInt16(total))) + Data(be16(UInt16(sent))) + Data(be16(UInt16(n))) + chunk
            let r = try await send(.desfireSetCredential, payload, ok: [Status.success, 0x69])
            guard r.status == Status.success else { throw ClientError.status(r.status) }
            sent += n
            progress?(sent, total)
        }
    }

    public func desfireGetCredential(progress: ((Int, Int) -> Void)? = nil) async throws -> Data {
        var out = Data(); var total: Int?; var offset = 0
        while total == nil || offset < total! {
            let r = try await send(.desfireGetCredential, Data(be16(UInt16(offset))), ok: [Status.success])
            guard r.data.count >= 6 else { throw ClientError.badReply }
            let gotTotal = Int((UInt16(r.data[0]) << 8) | UInt16(r.data[1]))
            let gotOffset = Int((UInt16(r.data[2]) << 8) | UInt16(r.data[3]))
            let chunkLen = Int((UInt16(r.data[4]) << 8) | UInt16(r.data[5]))
            guard gotOffset == offset else { throw ClientError.badReply }
            if total == nil { total = gotTotal }
            out += r.data.suffix(from: 6).prefix(chunkLen)
            offset += chunkLen
            progress?(offset, total ?? 0)
            if chunkLen == 0 { break }
        }
        return out
    }

    public func desfireGetInfo() async throws -> DesfireInfo {
        let r = try await send(.desfireGetInfo, Data(), ok: [Status.success])
        guard r.data.count >= 20 else { throw ClientError.badReply }
        let d = r.data
        let uidLen = Int(d[0])
        return DesfireInfo(uid: d[1..<(1+uidLen)], numApps: d[8], numFiles: d[9],
                            poolUsed: (UInt16(d[10]) << 8) | UInt16(d[11]),
                            poolSize: (UInt16(d[12]) << 8) | UInt16(d[13]),
                            credSize: (UInt16(d[14]) << 8) | UInt16(d[15]),
                            maxApps: d[16], maxKeys: d[17], maxFiles: d[18], piccAuthCommand: d[19])
    }

    public func desfireFactoryBlank(uid: Data = Data()) async throws -> Data {
        let payload = uid.isEmpty ? Data() : Data([UInt8(uid.count)]) + uid
        return try await send(.desfireFactoryBlank, payload, ok: [Status.success]).data
    }

    public func desfireGetStats() async throws -> DesfireStats {
        let r = try await send(.desfireGetStats, Data(), ok: [Status.success])
        guard r.data.count >= 10 else { throw ClientError.badReply }
        func u16(_ o: Int) -> UInt16 { (UInt16(r.data[o]) << 8) | UInt16(r.data[o+1]) }
        var s = DesfireStats(framesRx: u16(0), framesTx: u16(2), engineErrors: u16(4), maxHandlerUs: u16(6), entropyStarvations: u16(8))
        if r.data.count >= 18 {
            s.activationRequests = u16(10); s.atqaTx = u16(12); s.fdtTimeouts = u16(14); s.maxResetUs = u16(16)
        }
        return s
    }

    public func desfireReaderAuthIso7816(keyNo: UInt8, algorithm: DesfireAuthAlgorithm, key: Data, aid: Data? = nil) async throws -> Data {
        let table: [DesfireAuthAlgorithm: (UInt8, Int)] = [.tdea2: (0x02, 16), .tdea3: (0x04, 24), .aes: (0x09, 16)]
        guard let (algByte, wantLen) = table[algorithm], key.count == wantLen, keyNo <= 0x1F else { throw ClientError.badReply }
        let hasAid = aid != nil
        if hasAid { guard aid!.count == 3 else { throw ClientError.badReply } }
        let aidBytes = aid ?? Data([0, 0, 0])
        let keyRef: UInt8 = (hasAid ? 0x80 : 0x00) | keyNo
        let payload = Data([hasAid ? 1 : 0]) + aidBytes + Data([keyRef, algByte, UInt8(wantLen)]) + key
        return try await send(.desfireReaderAuthIso7816, payload, timeout: 3, ok: [Status.hfOK]).data
    }

    public func desfireReaderGetVersion() async throws -> Data {
        try await send(.desfireReaderGetVersion, Data(), timeout: 3, ok: [Status.hfOK]).data
    }
}
