import Foundation

// offline device with enough state for the UI
@MainActor
public final class DemoTransport: Transport {
    public var onReceive: ((Data) -> Void)?
    public private(set) var log: [Frame] = []
    private var parser = FrameParser()
    private var active = 0
    private var slots = (0..<8).map { Slot(id: $0) }
    private var emu: [UInt16: Data] = [:]   // get command -> stored value
    // 13-byte GET_DEVICE_SETTINGS blob (version, animation, 4 button configs, pairing enable, 6-byte key);
    // sleep timeout lives separately, matching the firmware's own GET/SET_SLEEP_TIMEOUT command.
    private var settings: [UInt8] = [8, 0, 1, 2, 3, 3, 0] + Array("123456".utf8)
    private var sleepTimeout: UInt8 = 8
    private var mf1 = [UInt8](repeating: 0, count: 256 * 16)
    private var mfu = [UInt8](repeating: 0, count: 45 * 4)
    private var mf1Config: [UInt8] = [0, 0, 0, 0, 0]
    private var desPendingCmd: UInt8 = 0
    private var desStep = 0

    public init() {
        slots[0] = Slot(id: 0, hfType: 1001, lfType: 100, hfEnabled: true, lfEnabled: true,
                        hfNick: "Office", lfNick: "Garage")
        for p in LFProtocol.all {
            if let g = p.get { emu[g.rawValue] = Self.sample(p) }
        }
    }

    static func sample(_ p: LFProtocol) -> Data {
        if p.isText { return Data("CAFEBABE".utf8) }
        if p.id == 200 { return HIDProx(format: 1, fc: 1, cn: 42).payload }
        return Data((0..<p.length).map { UInt8($0 + 1) })
    }

    public func write(_ data: Data) {
        for f in parser.feed(data) {
            log.append(f)
            let r = reply(f)
            Task { @MainActor [weak self] in self?.onReceive?(r.encoded) }
        }
    }

    private func reply(_ f: Frame) -> Frame {
        let d = [UInt8](f.data)
        func ok(_ b: [UInt8] = [], _ s: UInt16 = Status.success) -> Frame {
            Frame(command: f.command, status: s, data: Data(b))
        }
        guard let cmd = Cmd(rawValue: f.command) else { return ok() }
        let i = Int(d.first ?? 0) & 7

        if let p = LFProtocol.all.first(where: { $0.scan == cmd }) {
            let prefix = cmd == .em410xScan || cmd == .fdxbScan ? be16(p.id) : []
            return ok(prefix + Array(Self.sample(p)), Status.lfOK)
        }
        if LFProtocol.all.contains(where: { $0.write == cmd }) { return ok([], Status.lfOK) }
        if let p = LFProtocol.all.first(where: { $0.set == cmd }), let g = p.get {
            emu[g.rawValue] = f.data
            return ok()
        }
        if let v = emu[f.command] { return ok(Array(v)) }

        switch cmd {
        case .getAppVersion: return ok([2, 0])
        case .getGitVersion: return ok(Array("demo".utf8))
        case .getDeviceChipID: return ok([0, 1, 2, 3, 4, 5, 6, 7])
        case .getDeviceModel: return ok([0])
        case .getBatteryInfo: return ok(be16(4100) + [90])
        case .getActiveSlot: return ok([UInt8(active)])
        case .setActiveSlot: active = i
        case .getSlotInfo: return ok(slots.flatMap { be16($0.hfType) + be16($0.lfType) })
        case .getEnabledSlots: return ok(slots.flatMap { [$0.hfEnabled ? 1 : 0, $0.lfEnabled ? 1 : 0] })
        case .getAllSlotNicks:
            var out: [UInt8] = []
            for n in slots.flatMap({ [$0.hfNick, $0.lfNick] }) {
                out.append(UInt8(n.utf8.count))
                out += Array(n.utf8)
            }
            return ok(out)
        case .setSlotTagType where d.count == 3:
            let t = UInt16(d[1]) << 8 | UInt16(d[2])
            if t >= 1000 { slots[i].hfType = t } else { slots[i].lfType = t }
        case .setSlotEnable where d.count == 3:
            if d[1] == Sense.hf.rawValue { slots[i].hfEnabled = d[2] != 0 }
            else { slots[i].lfEnabled = d[2] != 0 }
        case .setSlotTagNick where d.count >= 2:
            let n = String(decoding: d.dropFirst(2), as: UTF8.self)
            if d[1] == Sense.hf.rawValue { slots[i].hfNick = n } else { slots[i].lfNick = n }

        case .hf14aScan:
            return ok([4, 0xDE, 0xAD, 0xBE, 0xEF, 0x04, 0x00, 0x08, 0], Status.hfOK)
        case .hf14aRaw:
            // Echo a benign 16-byte block-read-shaped reply so offline/demo
            // mode round-trips hf14aRaw like real hardware (hfOK, not the
            // generic success status -- the client checks for hfOK).
            return ok([UInt8](repeating: 0xFF, count: 16), Status.hfOK)
        case .lfSearch: return ok(be16(100) + [0xDE, 0xAD, 0xBE, 0xEF, 0x88], Status.lfOK)
        case .em4x05Scan: return ok(be32(0x00040000) + be32(0x12345678) + be32(0) + [0], Status.lfOK)
        case .ioProxCompose: return ok(d + [UInt8](repeating: 0, count: 12))
        case .ioProxDecodeRaw: return ok([0x26, 0x01, 0, 0] + [UInt8](d.prefix(8)))
        case .getFreeMemory: return ok(be32(96 * 1024) + be32(256 * 1024))
        case .hf14aLockUid: return ok([])
        case .st25tbScan:
            // uid(8) chipId(1) known(1) total(1) blocks(17*4) -- known product,
            // full 17 blocks, so st25tbLoadToSlot()'s "known + all 17 blocks"
            // guard passes in Demo mode too (this case had no canned reply
            // before, so both the plain scan button and load-to-slot would
            // have thrown Status.success instead of the hfOK this binding
            // requires).
            let blocks = (0..<17).flatMap { i in [UInt8(i), UInt8(i), UInt8(i), UInt8(i)] }
            return ok([0xDE, 0xAD, 0xBE, 0xEF, 0x00, 0x11, 0x22, 0x33, 0x0B, 1, 17] + blocks, Status.hfOK)
        case .st25tbSetEmuData: return ok([], Status.hfOK)
        case .mf0UlcAuth: return ok([], Status.hfOK)
        case .mf0UlcRead where d.count >= 2: return ok([UInt8](repeating: 0, count: Int(d[d.count - 1]) * 4), Status.hfOK)
        case .mf0UlcWrite: return ok([], Status.hfOK)
        case .mf0UlcSetKey: return ok([], Status.hfOK)
        case .hf14bCtsDump: return ok([0x50, 0x12] + [0xDE, 0xAD, 0xBE, 0xEF] + [16] + [UInt8](repeating: 0, count: 32), Status.hfOK)
        case .mfplusGetInfo: return ok([3, 0x00, 0x01])
        case .mfplusWritePerso: return ok([0x90])
        case .mfplusCommitPerso: return ok([0x90])
        case .mf1MagicAuth: return ok([], Status.hfOK)
        case .hf14aPassiveRecv: return ok([], Status.hfNoTag)
        case .st25taGetInfo: return ok(be16(256) + [UInt8](repeating: 0, count: 15) + [UInt8](repeating: 0, count: 32))
        case .st25taReadNdef: return ok([UInt8](repeating: 0, count: Int(d.last ?? 0)))
        case .st25taWriteNdef: return ok([])
        case .st25taSetConfig: return ok([])
        case .hf14a4ApduRecv: return ok([0x00, 0xA4, 0x04, 0x00, 0x07, 0xA0, 0x00, 0x00, 0x00, 0x03, 0x10, 0x10], Status.success)
        case .hf14a4ApduSend: return ok([])
        case .lfXtalStart: return ok([])
        case .lfXtalRead: return ok(be32(12345) + [0, 1])
        case .lfXtalStop: return ok(be32(54321) + [1, 0])
        case .mf1CheckKeysOfSectors where d.count >= 16:
            // Synthesize a plausible "found everything not masked" response
            // (490 bytes: 10-byte found bitmap + 80 x 6-byte key slots) using
            // whichever key the caller sent first, so Demo Device's "Check
            // All Sectors" has something to show instead of erroring out.
            let mask = [UInt8](d.prefix(10))
            let key = Array(d[10..<16])
            var found = [UInt8](repeating: 0, count: 10)
            var slots = [UInt8](repeating: 0, count: 480)
            for bit in 0..<80 where (mask[bit / 8] >> (7 - bit % 8)) & 1 == 0 {
                found[bit / 8] |= 1 << (7 - bit % 8)
                slots.replaceSubrange((6 * bit)..<(6 * bit + 6), with: key)
            }
            return ok(found + slots, Status.hfOK)
        case .adcGenericRead: return ok([UInt8](repeating: 0x80, count: 64), Status.lfOK)
        case .t55Write: return ok([], Status.lfOK)
        case .t55Read: return ok(be16(32) + [0x00, 0x08, 0x80, 0xE0], Status.lfOK)
        case .hitag2Read, .hitag2CryptoRead, .hitag2Crack:
            return ok((0..<32).map { UInt8($0) }, Status.lfOK)
        case .hitag2GetEmu: return ok((0..<32).map { UInt8($0) })
        case .hitag2GetNonces: return ok([1, 1, 2, 3, 4, 5, 6, 7, 8])
        case .hitag2GenNonces: return ok([d.last ?? 0], Status.lfOK)
        case .hitag2Raw: return ok([0, 0, 0, 0, 1, 3, 32, 48, 32], Status.lfOK)

        case .getDeviceSettings: return ok(settings)
        case .setAnimationMode where d.count == 1: settings[1] = d[0]
        case .setButtonConfig where d.count == 2: settings[d[0] == 65 ? 2 : 3] = d[1]
        case .setLongButtonConfig where d.count == 2: settings[d[0] == 65 ? 4 : 5] = d[1]
        case .setPairingEnable where d.count == 1: settings[6] = d[0]
        case .setPairingKey where d.count == 6: settings.replaceSubrange(7..<13, with: d)
        case .getSleepTimeout: return ok([sleepTimeout])
        case .setSleepTimeout where d.count == 1: sleepTimeout = d[0]
        case .getBleName: return ok(Array("ChameleonUltra".utf8))
        case .getXtalTrim: return ok([0, 0])

        case .getAntiColl: return ok([4, 0xDE, 0xAD, 0xBE, 0xEF, 0x04, 0x00, 0x08, 0])
        case .mf1GetConfig: return ok(mf1Config)
        case .mf1SetDetection where d.count == 1: mf1Config[0] = d[0]
        case .mf1SetGen1a where d.count == 1: mf1Config[1] = d[0]
        case .mf1SetGen2 where d.count == 1: mf1Config[2] = d[0]
        case .mf1SetBlockAntiColl where d.count == 1: mf1Config[3] = d[0]
        case .mf1SetWriteMode where d.count == 1: mf1Config[4] = d[0]
        case .mf1GetPrng, .mf1GetFieldOffReset: return ok([0])
        case .mf1ReadBlock where d.count == 2:
            let a = Int(d[0]) * 16, b = min(a + Int(d[1]) * 16, mf1.count)
            return ok(Array(mf1[a..<b]))
        case .mf1WriteBlock where d.count == 17:
            let a = Int(d[0]) * 16
            mf1.replaceSubrange(a..<(a + 16), with: d[1...])
        case .mf1DetectionCount: return ok(be32(1))
        case .mf1DetectionLog: return ok([3, 0] + [UInt8](repeating: 0xAA, count: 16))
        case .mfuGetConfig: return ok([0, 0, 0])
        case .mfuPageCount: return ok([45])
        case .mfuReadPage where d.count == 2:
            let a = Int(d[0]) * 4, b = min(a + Int(d[1]) * 4, mfu.count)
            return ok(Array(mfu[a..<b]))
        case .mfuWritePage where d.count == 6 && Int(d[0]) < 45:
            mfu.replaceSubrange((Int(d[0]) * 4)..<(Int(d[0]) * 4 + 4), with: d[2...])
        case .mfuGetVersion: return ok([0, 4, 4, 2, 1, 0, 0x0F, 3])
        case .mfuGetSignature: return ok([UInt8](repeating: 0, count: 32))
        case .mfuGetCounter: return ok([0, 0, 0, 0xBD])
        case .mfuResetAuth: return ok([0])
        case .mfuDetectionCount: return ok(be32(0))

        case .hf14aGetConfig: return ok([0, 0, 0, 0])
        case .hf14aSetConfig: break
        case .getDeviceCapabilities:
            return ok(be16(2000) + be16(2017) + be16(2020) + be16(3000) + be16(7000))
        case .wipeFds: break
        case .bleBench where d.count == 2:
            let n = Int(d[0]) << 8 | Int(d[1])
            return ok([UInt8](repeating: 0, count: n))
        case .hf14a4ReaderApdu where d.count >= 5 && d[0] == 0x90:
            // Native-ISO DESFire envelope: CLA=90 INS=cmd P1 P2 Lc [data] Le.
            // Canned replies for GetVersion (0x60/0xAF) and GetApplicationIDs
            // (0x6A/0xAF) so Demo Device's "Scan: Version + AIDs" has
            // something plausible to show -- everything else just OKs.
            let insByte = d[1]
            func wrapped(_ payload: [UInt8], _ sw2: UInt8) -> Frame { ok(payload + [0x91, sw2]) }
            if insByte == 0x60 { desPendingCmd = 0x60; desStep = 0 }
            else if insByte == 0x6A { desPendingCmd = 0x6A; desStep = 0 }
            if insByte == 0x60 {
                return wrapped([0x04, 0x01, 0x01, 0x01, 0x00, 0x16, 0x05], 0xAF)
            } else if insByte == 0x6A {
                return wrapped([0x01, 0x02, 0x03, 0x02, 0x03, 0x04], 0x00)
            } else if insByte == 0xAF && desPendingCmd == 0x60 {
                desStep += 1
                if desStep == 1 { return wrapped([0x04, 0x01, 0x01, 0x01, 0x00, 0x16, 0x05], 0xAF) }
                // UID(7) + batch(5) + prod week + prod year
                return wrapped([0xDE, 0xAD, 0xBE, 0xEF, 0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x25, 0x24], 0x00)
            } else if insByte == 0x5A {
                return wrapped([], 0x00)
            }
            return wrapped([], 0x00)
        case .hf14aAuthTrace where d.count >= 8:
            // Synthesize a minimal-but-decodable auth exchange so Demo mode's
            // HF Trace screen has something to show: ANTICOLL reply, SAK,
            // AUTH nt, NR||AR -- bit-count headers in hf14aSniff's own format.
            func frame(_ bytes: [UInt8], isTx: Bool) -> [UInt8] {
                let bits = bytes.count * 8
                let hdr = bits | (isTx ? 0x8000 : 0)
                return [UInt8(hdr >> 8), UInt8(hdr & 0xFF)] + bytes
            }
            var buf: [UInt8] = []
            buf += frame([0xDE, 0xAD, 0xBE, 0xEF, 0x04], isTx: true)
            buf += frame([0x08], isTx: true)
            buf += frame([d[0], d[1], d[2], d[3], d[4], d[5], d[6]], isTx: false)
            buf += frame([0x11, 0x22, 0x33, 0x44], isTx: true)
            buf += frame([0x55, 0x66, 0x77, 0x88, 0x99, 0xAA, 0xBB, 0xCC], isTx: false)
            buf += frame([0xDD, 0xEE, 0xFF, 0x00], isTx: true)
            return ok(buf, Status.hfOK)
        default: break
        }
        return ok()
    }
}
