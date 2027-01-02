import Foundation

// MARK: - MIFARE Classic key type (matches firmware MfcKeyType: 0x60 = A, 0x61 = B)
public enum MfcKeyType: UInt8, Sendable { case a = 0x60, b = 0x61 }

public struct DarksideResult: Sendable, Equatable {
    public let uid: UInt32, nt1: UInt32, par: UInt64, ks1: UInt64, nr: UInt32, ar: UInt32
}

public enum DarksideStatus: UInt8, Sendable {
    case ok = 0           // recovered the parameters
    case cantFixNt = 1    // PRNG is unpredictable, darkside not applicable
    case luckyAuthOk = 2  // tag authed with a default/weak key directly
    case noNakSent = 3    // tag didn't send the expected enc(nak)
    case tagChanged = 4   // tag changed mid-attack, retry
}

public struct NestedNt: Sendable, Equatable { public let nt: UInt32, ntEnc: UInt32, par: UInt8? }

public struct MfcKeyFound: Sendable, Equatable { public let sector: Int, type: MfcKeyType, key: Data }

/// common/default MIFARE Classic keys (the usual libnfc/mfoc/PM3 dictionary entries)
public let mf1DefaultKeys: [Data] = [
    "FFFFFFFFFFFF", "000000000000", "A0A1A2A3A4A5", "D3F7D3F7D3F7", "B0B1B2B3B4B5",
    "4D3A99C351DD", "1A982C7E459A", "AABBCCDDEEFF", "714C5C886E97", "587EE5F9350F",
    "A0478CC39091", "533CB6C723F6", "8FD0A4F256E9",
].compactMap { Data(hex: $0) }

/// MIFARE Classic variant + sector count from a scanned SAK byte, using
/// Proxmark3's masked-SAK tree (detect_nxp_card / hf mf autopwn), not an
/// exact-byte match: b2 clear marks a Crypto1 Classic; b4+b5 set is the 2K/4K
/// family (2K when b1 set, else 4K); b4 set with b5 clear and b1 set is Mini;
/// everything else is 1K. An exact table sized a 1K Renfe (SAK 0x10) as 2K.
public func mf1SizeFromSAK(_ sak: UInt8) -> (name: String, sectorCount: Int) {
    if sak & 0x02 == 0 && sak & 0x18 == 0x18 {
        return sak & 0x01 != 0 ? ("2K", 32) : ("4K", 40)
    }
    if sak & 0x1A == 0x08 && sak & 0x01 != 0 {
        return ("Mini", 5)
    }
    return ("1K", 16)
}

/// Mask for mf1CheckKeysOfSectors covering a card with `sectorCount` sectors.
///
/// BUG FIX (verified against firmware/application/src/rfid/reader/hf/
/// mf1_toolbox.c's mf1_toolbox_check_keys_of_sectors): a set mask bit means
/// SKIP that (sector, key type) slot, not "check" it -- `maskSector & 0b10`
/// skips key A, `maskSector & 0b1` skips key B, and the all-zero mask
/// chameleon_cmd.py defaults to means "check everything". The previous
/// version of this function set bits for the sectors IN range and left the
/// out-of-range tail clear, which is backwards: it told the firmware to
/// SKIP every real sector and attempt the out-of-range ones instead. Worse,
/// the firmware loop runs i=0..<40 unconditionally and `return`s the whole
/// scan early the moment an auth attempt against a nonexistent sector comes
/// back STATUS_HF_TAG_NO -- so on anything smaller than a 4K card (i.e. most
/// MIFARE Classic tags) this could abort before a single real sector was
/// checked. Correct direction: leave the real sectors clear (checked) and
/// set the tail beyond sectorCount (skipped), so the scan never walks off
/// the end of a smaller card.
public func mf1SectorMask(_ sectorCount: Int) -> Data {
    var bits = [UInt8](repeating: 0, count: 10)
    for bit in min(sectorCount * 2, 80)..<80 { bits[bit / 8] |= 1 << (7 - bit % 8) }
    return Data(bits)
}

extension Client {
    // MARK: Reader attacks

    public func mf1DetectSupport() async throws -> Bool {
        let r = try await send(.mf1DetectSupport, Data(), ok: [Status.hfOK])
        return r.status == Status.hfOK
    }

    /// 0 = static, 1 = weak (hardnested feasible), 2 = hard (random)
    public func mf1DetectPrng() async throws -> UInt8 {
        let r = try await send(.mf1DetectPrng, Data(), ok: [Status.hfOK])
        guard r.data.count >= 1 else { throw ClientError.badReply }
        return r.data[0]
    }

    /// Pins the device's own tag-select logic (scan/auto-select, and
    /// hf14aRaw's auto-select option) to one known tag by UID instead of it
    /// running blind anticollision and landing on whichever tag answers
    /// first -- lets mf1DetectPrng/mf1DetectNtDist and magic-card probes
    /// target one specific already-enumerated tag safely when more than one
    /// tag is in the field. Matches chameleon_cmd.py's hf14a_lock_uid.
    /// This is global firmware state, not scoped to one command -- always
    /// call unlockUid() when done.
    public func hf14aLockUid(uid: Data, sak: UInt8 = 0, atqa: Data = Data([0, 0])) async throws {
        guard [4, 7, 10].contains(uid.count), atqa.count == 2 else { throw ClientError.badReply }
        let cascade = UInt8((uid.count - 1) / 3)
        let d = Data([cascade, UInt8(uid.count)]) + uid + Data([sak]) + atqa
        _ = try await send(.hf14aLockUid, d, ok: [Status.success])
    }

    public func hf14aUnlockUid() async throws {
        _ = try await send(.hf14aLockUid, Data(), ok: [Status.success])
    }

    public func mf1DarksideAcquire(block: UInt8, type: MfcKeyType, firstRecover: Bool, syncMax: UInt8) async throws -> (DarksideStatus, DarksideResult?) {
        let d = Data([type.rawValue, block, firstRecover ? 1 : 0, syncMax])
        let r = try await send(.mf1DarksideAcquire, d, timeout: Double(syncMax) * 10 + 5, ok: [Status.hfOK])
        guard r.data.count >= 1 else { throw ClientError.badReply }
        let status = DarksideStatus(rawValue: r.data[0]) ?? .tagChanged
        guard status == .ok, r.data.count >= 33 else { return (status, nil) }
        var o = 1
        func u32() -> UInt32 { defer { o += 4 }; return be32(r.data, o) }
        func u64() -> UInt64 { defer { o += 8 }; return be64(r.data, o) }
        let uid = u32(); let nt1 = u32(); let par = u64(); let ks1 = u64(); let nr = u32(); let ar = u32()
        return (status, DarksideResult(uid: uid, nt1: nt1, par: par, ks1: ks1, nr: nr, ar: ar))
    }

    public func mf1DetectNtDist(blockKnown: UInt8, typeKnown: MfcKeyType, keyKnown: Data) async throws -> (uid: UInt32, dist: UInt32) {
        let d = Data([typeKnown.rawValue, blockKnown]) + keyKnown
        let r = try await send(.mf1DetectNtDist, d, ok: [Status.hfOK])
        guard r.data.count >= 8 else { throw ClientError.badReply }
        return (be32(r.data, 0), be32(r.data, 4))
    }

    public func mf1NestedAcquire(blockKnown: UInt8, typeKnown: MfcKeyType, keyKnown: Data, blockTarget: UInt8, typeTarget: MfcKeyType) async throws -> [NestedNt] {
        let d = Data([typeKnown.rawValue, blockKnown]) + keyKnown + Data([typeTarget.rawValue, blockTarget])
        let r = try await send(.mf1NestedAcquire, d, ok: [Status.hfOK])
        var out: [NestedNt] = []
        var o = 0
        while o + 9 <= r.data.count {
            out.append(NestedNt(nt: be32(r.data, o), ntEnc: be32(r.data, o + 4), par: r.data[o + 8]))
            o += 9
        }
        return out
    }

    public func mf1StaticNestedAcquire(blockKnown: UInt8, typeKnown: MfcKeyType, keyKnown: Data, blockTarget: UInt8, typeTarget: MfcKeyType) async throws -> (uid: UInt32, nts: [(nt: UInt32, ntEnc: UInt32)]) {
        let d = Data([typeKnown.rawValue, blockKnown]) + keyKnown + Data([typeTarget.rawValue, blockTarget])
        let r = try await send(.mf1StaticNestedAcquire, d, ok: [Status.hfOK])
        guard r.data.count >= 4 else { throw ClientError.badReply }
        let uid = be32(r.data, 0)
        var nts: [(UInt32, UInt32)] = []
        var o = 4
        while o + 8 <= r.data.count { nts.append((be32(r.data, o), be32(r.data, o + 4))); o += 8 }
        return (uid, nts)
    }

    public func mf1HardNestedAcquire(slow: Bool, blockKnown: UInt8, typeKnown: MfcKeyType, keyKnown: Data, blockTarget: UInt8, typeTarget: MfcKeyType) async throws -> Data {
        let d = Data([slow ? 1 : 0, typeKnown.rawValue, blockKnown]) + keyKnown + Data([typeTarget.rawValue, blockTarget])
        let r = try await send(.mf1HardNestedAcquire, d, timeout: 30, ok: [Status.hfOK])
        return r.data
    }

    public func mf1AuthOneKeyBlock(block: UInt8, type: MfcKeyType, key: Data) async throws -> Bool {
        let d = Data([type.rawValue, block]) + key
        let r = try await send(.mf1AuthOneKeyBlock, d, ok: [Status.hfOK, 0x06])
        return r.status == Status.hfOK
    }

    public func mf1ReadOneBlock(block: UInt8, type: MfcKeyType, key: Data) async throws -> Data {
        let d = Data([type.rawValue, block]) + key
        let r = try await send(.mf1ReadOneBlock, d, ok: [Status.hfOK])
        return r.data
    }

    public func mf1WriteOneBlock(block: UInt8, type: MfcKeyType, key: Data, blockData: Data) async throws {
        guard blockData.count == 16 else { throw ClientError.badReply }
        let d = Data([type.rawValue, block]) + key + blockData
        _ = try await send(.mf1WriteOneBlock, d, ok: [Status.hfOK])
    }

    public func mf1CheckKeysOnBlock(block: UInt8, type: MfcKeyType, keys: [Data]) async throws -> Data? {
        guard (1...83).contains(keys.count), keys.allSatisfy({ $0.count == 6 }) else { throw ClientError.badReply }
        let d = Data([block, type.rawValue, UInt8(keys.count)]) + keys.reduce(Data(), +)
        let r = try await send(.mf1CheckKeysOnBlock, d, timeout: 10, ok: [Status.hfOK])
        guard r.status == Status.hfOK, r.data.count == 7, r.data[0] != 0 else { return nil }
        return r.data.suffix(6)
    }

    /// mask: 10 bytes, one bit per (sector, key type) slot, MSB-first across 80 bits.
    public func mf1CheckKeysOfSectors(mask: Data, keys: [Data]) async throws -> [MfcKeyFound] {
        guard mask.count == 10, (1...83).contains(keys.count) else { throw ClientError.badReply }
        let d = mask + keys.reduce(Data(), +)
        let r = try await send(.mf1CheckKeysOfSectors, d, timeout: Double(keys.count) * 2 + 5, ok: [Status.hfOK])
        guard r.data.count == 490 else { return [] }
        var out: [MfcKeyFound] = []
        for bit in 0..<80 {
            let byte = r.data[bit / 8]; let found = (byte >> (7 - bit % 8)) & 1 == 1
            guard found else { continue }
            let key = r.data[(6 * bit + 10)..<(6 * bit + 16)]
            out.append(MfcKeyFound(sector: bit / 2, type: bit % 2 == 0 ? .a : .b, key: key))
        }
        return out
    }

    public func mf1ManipulateValueBlock(srcBlock: UInt8, srcType: MfcKeyType, srcKey: Data, op: UInt8, operand: Int32, dstBlock: UInt8, dstType: MfcKeyType, dstKey: Data) async throws {
        var d = Data([srcType.rawValue, srcBlock]) + srcKey + Data([op])
        d += Data(be32(UInt32(bitPattern: operand)))
        d += Data([dstType.rawValue, dstBlock]) + dstKey
        _ = try await send(.mf1ManipulateValueBlock, d, ok: [Status.hfOK])
    }

    // MARK: Ultralight / NTAG password auth (separate from the UID-reuse auth in Commands.swift)

    public func mf0UlcAuth(key16: Data) async throws -> Bool {
        guard key16.count == 16 else { throw ClientError.badReply }
        let r = try await send(.mf0UlcAuth, key16, ok: [Status.hfOK, 0x06])
        return r.status == Status.hfOK
    }

    public func mf0UlcRead(key16: Data, page: UInt8, count: UInt8) async throws -> Data {
        let r = try await send(.mf0UlcRead, key16 + Data([page, count]), ok: [Status.hfOK])
        return r.data
    }

    public func mf0UlcWrite(key16: Data, page: UInt8, page4: Data) async throws {
        guard page4.count == 4 else { throw ClientError.badReply }
        _ = try await send(.mf0UlcWrite, key16 + Data([page]) + page4, ok: [Status.hfOK])
    }

    public func mf0UlcSetKey(oldKey16: Data, newKey16: Data) async throws {
        _ = try await send(.mf0UlcSetKey, oldKey16 + newKey16, ok: [Status.hfOK])
    }

    // MARK: Raw 14A / sniff

    public struct Raw14AOptions: Sendable {
        public var activateField = true, waitResponse = true, appendCrc = true
        public var autoSelect = true, keepField = false, checkResponseCrc = true
        public init() {}
    }

    public func hf14aRaw(_ options: Raw14AOptions, data: Data = Data(), bitlen: Int? = nil, timeoutMs: Int = 100) async throws -> Data {
        var flags: UInt8 = 0
        if options.activateField { flags |= 1 << 7 }
        if options.waitResponse { flags |= 1 << 6 }
        if options.appendCrc { flags |= 1 << 5 }
        if options.autoSelect { flags |= 1 << 4 }
        if options.keepField { flags |= 1 << 3 }
        if options.checkResponseCrc { flags |= 1 << 2 }
        let bits = UInt16(bitlen ?? data.count * 8)
        let payload = Data([flags]) + Data(be16(UInt16(timeoutMs))) + Data(be16(bits)) + data
        let r = try await send(.hf14aRaw, payload, timeout: Double(timeoutMs) / 1000 + 1, ok: [Status.hfOK])
        return r.data
    }

    public func hf14aSniff(timeoutMs: Int = 5000, tap: Bool = false) async throws -> Data {
        let ms = UInt16(max(1, min(30000, timeoutMs)))
        let r = try await send(.hf14aSniff, Data(be16(ms)) + Data([tap ? 1 : 0]), timeout: Double(ms) / 1000 + 5, ok: [Status.hfOK])
        return r.data
    }

    /// Reader-mode: polls for a real card, then anticoll+SELECT+AUTH it with
    /// the given key, capturing every wire frame (same buffer format as
    /// hf14aSniff: BE16 bit-count header per frame, bit15 = card->reader).
    /// Status is the frame's own status, not embedded in the data: hfOK on a
    /// successful auth, hfNoTag if no card answered, something else if the
    /// card answered but the auth failed -- the caller still gets back
    /// whatever frames were captured before the failure.
    public func hf14aAuthTrace(block: UInt8, keyType: MfcKeyType, key: Data, timeoutMs: Int = 5000) async throws -> (status: UInt16, frames: Data) {
        guard key.count == 6 else { throw ClientError.badReply }
        let ms = UInt16(max(1, min(30000, timeoutMs)))
        let payload = Data([keyType.rawValue, block]) + key + Data(be16(ms))
        let r = try await send(.hf14aAuthTrace, payload, timeout: Double(ms) / 1000 + 3, ok: [Status.hfOK, Status.hfNoTag, 0x03])
        return (r.status, r.data)
    }

    public func lfSniff(timeoutMs: Int = 2000, passive: Bool = false) async throws -> Data {
        // DATA_CMD_LF_SNIFF is registered with before_reader_run (app_cmd.c),
        // which only checks the device mode -- it does NOT switch it, and
        // rejects with STATUS_DEVICE_MODE_ERROR if we're not already in
        // reader mode. The CLI's `lf sniff` (cli_lf.py's LFSniff) gets this
        // for free from ReaderRequiredUnit.before_exec, unconditionally
        // (even for --passive); matched here explicitly since this client
        // has no such shared pre-hook.
        try await setReaderMode(true)
        let ms = UInt16(max(1, min(10000, timeoutMs)))
        let r = try await send(.lfSniff, Data(be16(ms)) + Data([passive ? 1 : 0]), timeout: Double(ms) / 1000 + 2, ok: [Status.lfOK])
        return r.data
    }

    // MARK: HF14A-4 emulated-tag helpers (static response / reader APDU / EMV static capture)

    /// Polls for an APDU a real reader sent to our emulated tag that's
    /// waiting on a response (the firmware holds the field with WTX while
    /// one is pending). Returns nil if none is pending right now (poll
    /// again) -- matches firmware's cmd_processor_hf14a_4_apdu_recv, which
    /// replies STATUS_HF_TAG_NO with no data in that case.
    public func hf14a4ApduRecv() async throws -> Data? {
        let r = try await send(.hf14a4ApduRecv, Data(), ok: [Status.success, Status.hfNoTag])
        return r.status == Status.success ? r.data : nil
    }

    /// Pushes the response for the APDU hf14a4ApduRecv() just returned,
    /// releasing the WTX hold. Matches cmd_processor_hf14a_4_apdu_send's
    /// wire format exactly: len_be16(2) + resp bytes.
    public func hf14a4ApduSend(_ resp: Data) async throws {
        let d = Data(be16(UInt16(resp.count))) + resp
        _ = try await send(.hf14a4ApduSend, d, ok: [Status.success])
    }

    // MARK: Magic-card generic auth, passive sniff gate test

    /// Raw reader-side auth against a magic (backdoor) card's own command byte
    /// -- e.g. 0x80 for Gen1a/GDM-style magic auth -- rather than the normal
    /// 0x60/0x61 MIFARE Classic auth. `keepField` leaves the antenna on
    /// afterwards for a follow-up hf14aRaw command (e.g. the magic write
    /// sequence), matching cmd_processor_mf1_magic_auth's own `keep_field`
    /// byte and its antenna-on/auth/antenna-off sequence in app_cmd.c.
    public func mf1MagicAuth(type: UInt8, block: UInt8, key6: Data, keepField: Bool = false) async throws {
        guard key6.count == 6 else { throw ClientError.badReply }
        let d = Data([type, block]) + key6 + Data([keepField ? 1 : 0])
        _ = try await send(.mf1MagicAuth, d, ok: [Status.hfOK])
    }

    /// Listen-only: with our own field off, wait up to `timeoutMs` for one
    /// card -> reader frame under an external reader's field (uplink sniff
    /// gate test). Returns nil if nothing was heard in time -- matches
    /// cmd_processor_hf14a_passive_recv, which replies STATUS_HF_TAG_NO with
    /// no data in that case rather than erroring.
    public func hf14aPassiveRecv(timeoutMs: UInt16 = 2000) async throws -> (errReg: UInt8, bits: Int, data: Data)? {
        let r = try await send(.hf14aPassiveRecv, Data(be16(timeoutMs)),
                                timeout: Double(timeoutMs) / 1000 + 2, ok: [Status.hfOK, Status.hfNoTag])
        guard r.status == Status.hfOK else { return nil }
        guard r.data.count >= 3 else { throw ClientError.badReply }
        let bits = (Int(r.data[1]) << 8) | Int(r.data[2])
        return (r.data[0], bits, r.data.suffix(from: 3))
    }

    // MARK: Magic-card generation probe

    public enum MagicGen: String, Sendable { case gen1a, gen4gdm = "gen4-gdm", gen3, gen4gtu = "gen4-gtu" }

    /// Probes for a magic/backdoor MIFARE Classic card: Gen1a (classic
    /// 0x40/0x43 backdoor wakeup+auth), Gen4/GDM (the same shape with
    /// 0x20/0x23), Gen3 (one-shot APDU unlock, re-locks itself after),
    /// Gen4/GTU (config-block read with the default all-zero password).
    /// Ported from cli_hf_mf.py's identify_magic_gen() byte-for-byte (same
    /// opts/timeouts/command bytes at every step) -- the Sailfish C++ original
    /// is a signal-driven state machine only because Qt's BLE round trips are
    /// async callbacks; Swift's async/await expresses the same four-probe
    /// chain directly, no step enum needed.
    ///
    /// `targetUid` (exactly 4 bytes), when given, lets each probe verify
    /// block 0 against a specific card's UID when more than one tag may be
    /// in the field; without it, an ACK alone is trusted, matching
    /// identify_magic_gen()'s own single-tag fallback. `sak`/`atqa` are only
    /// used (to call hf14aLockUid) when targetUid is given -- pass the same
    /// card's values from the scan that produced targetUid.
    ///
    /// identify_magic_gen()'s own docstring requires the caller to lock the
    /// UID (hf14a_lock_uid) before calling it with a target in a multi-tag
    /// field: "so gen3/gen4's auto_select stays pinned to it". The gen1a/GDM
    /// wakeup steps above don't need this -- their raw 7-bit frame carries
    /// no UID regardless of any lock, which is exactly why they read block 0
    /// back out and compare it to targetUid themselves. But the gen3/gen4
    /// probes below use Raw14AOptions.autoSelect (unchanged, true), which
    /// without a lock runs ordinary anticollision and answers from whichever
    /// tag answers first -- not necessarily the one the user pressed this
    /// button for. In a field with more than one tag, a genuinely magic
    /// gen3/gen4 card sitting next to the one being probed would get
    /// attributed to that *other* tag's UID: a real false positive, not a
    /// detection-logic bug. Locking here (and always unlocking after, success
    /// or failure) is what was missing.
    public func identifyMagicGen(targetUid: Data? = nil, sak: UInt8 = 0, atqa: Data = Data([0, 0])) async throws -> MagicGen? {
        if let u = targetUid, u.count != 4 { throw ClientError.badReply }
        var wakeup = Raw14AOptions(); wakeup.appendCrc = false; wakeup.autoSelect = false
        wakeup.keepField = true; wakeup.checkResponseCrc = false
        var readBlock = Raw14AOptions(); readBlock.autoSelect = false; readBlock.keepField = true
        var dropField = Raw14AOptions(); dropField.waitResponse = false; dropField.appendCrc = false
        dropField.autoSelect = false; dropField.keepField = false; dropField.checkResponseCrc = false
        var gen34 = Raw14AOptions(); gen34.activateField = false

        func ack(_ d: Data?) -> Bool { d?.first == 0x0A }

        func probe(wake: UInt8, verify: UInt8, result: MagicGen) async -> MagicGen? {
            let stage1 = try? await hf14aRaw(wakeup, data: Data([wake]), bitlen: 7, timeoutMs: 500)
            guard ack(stage1) else { _ = try? await hf14aRaw(dropField, timeoutMs: 200); return nil }
            var outcome: MagicGen?
            if targetUid == nil {
                outcome = result
            } else {
                let stage2 = try? await hf14aRaw(wakeup, data: Data([verify]), bitlen: 7, timeoutMs: 500)
                if ack(stage2) {
                    let block0 = try? await hf14aRaw(readBlock, data: Data([0x30, 0x00]), timeoutMs: 200)
                    if let b = block0, b.count >= 4, b.prefix(4) == targetUid { outcome = result }
                }
            }
            _ = try? await hf14aRaw(dropField, timeoutMs: 200)
            return outcome
        }

        if let r = await probe(wake: 0x40, verify: 0x43, result: .gen1a) { return r }
        if let r = await probe(wake: 0x20, verify: 0x23, result: .gen4gdm) { return r }

        if let target = targetUid {
            // Best-effort: if the lock itself fails (e.g. firmware too old),
            // fall through and still run the probes unlocked rather than
            // aborting the whole identify -- same single-tag-field behavior
            // as before this fix, just without the multi-tag guarantee.
            try? await hf14aLockUid(uid: target, sak: sak, atqa: atqa)
        }

        var gen34Result: MagicGen?
        if let gen3 = try? await hf14aRaw(gen34, data: Data([0x90, 0xFB, 0xCC, 0xCC, 0x00]), timeoutMs: 1000),
           gen3.count >= 2, gen3.suffix(2) == Data([0x90, 0x00]) {
            gen34Result = .gen3
        } else if let gen4 = try? await hf14aRaw(gen34, data: Data([0xCF, 0x00, 0x00, 0x00, 0x00, 0xC6]), timeoutMs: 1000),
                  !gen4.isEmpty {
            gen34Result = .gen4gtu
        }

        // Always unlock, whichever probe matched (or neither): this is
        // global firmware state, not scoped to this call, so leaving it
        // locked would pin every *other* tag-select operation -- scans,
        // auths, other probes -- to this one UID until something else
        // happens to clear it.
        if targetUid != nil { try? await hf14aUnlockUid() }
        return gen34Result
    }

    public func hf14a4SetAntiColl(uid: Data, atqa: Data, sak: UInt8, ats: Data) async throws {
        let d = Data([UInt8(uid.count)]) + uid + atqa + Data([sak, UInt8(ats.count)]) + ats
        _ = try await send(.hf14a4SetAntiColl, d, ok: [Status.success])
    }

    public func hf14a4AddStaticResponse(cmd: Data, resp: Data) async throws {
        let d = Data([UInt8(cmd.count)]) + cmd + Data(be16(UInt16(resp.count))) + resp
        _ = try await send(.hf14a4StaticResp, d, ok: [Status.success])
    }

    public func hf14a4ClearStaticResponses() async throws {
        _ = try await send(.hf14a4StaticResp, Data([0]), ok: [Status.success])
    }

    public struct StaticRespInfo: Sendable { public let flashCount: Int, flashBytes: Int, ramCount: Int, ramBytes: Int }

    public func hf14a4StaticRespInfo() async throws -> StaticRespInfo {
        let r = try await send(.hf14a4StaticRespInfo, Data(), ok: [Status.success])
        guard r.data.count >= 6 else { throw ClientError.badReply }
        return StaticRespInfo(flashCount: Int(r.data[0]), flashBytes: Int(UInt16(r.data[1]) << 8 | UInt16(r.data[2])),
                               ramCount: Int(r.data[3]), ramBytes: Int(UInt16(r.data[4]) << 8 | UInt16(r.data[5])))
    }

    public func hf14a4DumpStaticResponses() async throws -> [(cmd: Data, resp: Data)] {
        let r = try await send(.hf14a4StaticRespDump, Data(), ok: [Status.success])
        guard r.data.count >= 1 else { return [] }
        var out: [(Data, Data)] = []; var o = 1
        for _ in 0..<Int(r.data[0]) {
            guard o < r.data.count else { break }
            let cl = Int(r.data[o]); o += 1
            let c = r.data[o..<(o + cl)]; o += cl
            guard o < r.data.count else { break }
            let rl = Int(r.data[o]); o += 1
            let rr = r.data[o..<(o + rl)]; o += rl
            out.append((Data(c), Data(rr)))
        }
        return out
    }

    public func hf14a4EmvScan() async throws -> Data {
        let r = try await send(.hf14a4EmvScan, Data(), timeout: 10, ok: [Status.hfOK])
        return r.data
    }

    public func hf14bScan() async throws -> (atqb: Data, attrib: UInt8?) {
        let r = try await send(.hf14bScan, Data(), ok: [Status.hfOK])
        guard r.data.count >= 1 else { throw ClientError.badReply }
        let len = Int(r.data[0])
        let atqb = r.data[1..<(1 + len)]
        let attrib = r.data.count > 1 + len ? r.data[1 + len] : nil
        return (Data(atqb), attrib)
    }
}

func be32(_ d: Data, _ o: Int) -> UInt32 {
    (UInt32(d[o]) << 24) | (UInt32(d[o+1]) << 16) | (UInt32(d[o+2]) << 8) | UInt32(d[o+3])
}
func be64(_ d: Data, _ o: Int) -> UInt64 {
    var v: UInt64 = 0
    for i in 0..<8 { v = (v << 8) | UInt64(d[o+i]) }
    return v
}
