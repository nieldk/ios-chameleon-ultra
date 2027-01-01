import Foundation

public struct DeviceInfo: Equatable {
    public var version = "", git = "", chipID = "", model = ""
    public var millivolts = 0, percent = 0
    public init() {}

    /// Ultra has an LF antenna, Lite doesn't (matches the Sailfish app's
    /// isUltra property, which gates all LF scan/clone/emulate UI).
    public var isUltra: Bool { model.contains("Ultra") }
}

public struct Slot: Identifiable, Equatable {
    public let id: Int          // 0..7
    public var hfType: UInt16 = 0, lfType: UInt16 = 0
    public var hfEnabled = false, lfEnabled = false
    public var hfNick = "", lfNick = ""
}

public struct HF14ATag: Equatable {
    public let uid, atqa: Data
    public let sak: UInt8
    public let ats: Data
}

@MainActor
public extension Client {
    func deviceInfo() async throws -> DeviceInfo {
        var i = DeviceInfo()
        let v = [UInt8](try await send(.getAppVersion).data)
        guard v.count >= 2 else { throw ClientError.badReply }
        i.version = "\(v[0]).\(v[1])"
        i.git = String(decoding: try await send(.getGitVersion).data, as: UTF8.self)
        i.chipID = try await send(.getDeviceChipID).data.hex
        let m = [UInt8](try await send(.getDeviceModel).data)
        i.model = m.first == 0 ? "Chameleon Ultra" : "Chameleon Lite"
        let b = [UInt8](try await send(.getBatteryInfo).data)
        guard b.count >= 3 else { throw ClientError.badReply }
        i.millivolts = Int(b[0]) << 8 | Int(b[1])
        i.percent = Int(b[2])
        return i
    }

    func activeSlot() async throws -> Int {
        guard let b = try await send(.getActiveSlot).data.first else { throw ClientError.badReply }
        return Int(b)
    }

    func slots() async throws -> [Slot] {
        var out = (0..<8).map { Slot(id: $0) }
        let t = [UInt8](try await send(.getSlotInfo).data)
        let e = [UInt8](try await send(.getEnabledSlots).data)
        guard t.count >= 32, e.count >= 16 else { throw ClientError.badReply }
        for i in 0..<8 {
            out[i].hfType = UInt16(t[i * 4]) << 8 | UInt16(t[i * 4 + 1])
            out[i].lfType = UInt16(t[i * 4 + 2]) << 8 | UInt16(t[i * 4 + 3])
            out[i].hfEnabled = e[i * 2] != 0
            out[i].lfEnabled = e[i * 2 + 1] != 0
        }
        // len-prefixed HF then LF nick per slot
        var n = ArraySlice([UInt8](try await send(.getAllSlotNicks).data))
        func nick() -> String {
            guard let len = n.popFirst() else { return "" }
            let s = String(decoding: n.prefix(Int(len)), as: UTF8.self)
            n = n.dropFirst(Int(len))
            return s
        }
        for i in 0..<8 {
            out[i].hfNick = nick()
            out[i].lfNick = nick()
        }
        return out
    }

    func setActiveSlot(_ slot: Int) async throws {
        _ = try await send(.setActiveSlot, Data([UInt8(slot)]))
    }

    func setEnabled(_ slot: Int, _ sense: Sense, _ on: Bool) async throws {
        _ = try await send(.setSlotEnable, Data([UInt8(slot), sense.rawValue, on ? 1 : 0]))
        try await saveSlots()
    }

    // sets type, writes default data, enables and saves
    func initSlot(_ slot: Int, _ sense: Sense, type: UInt16) async throws {
        let d = Data([UInt8(slot)] + be16(type))
        _ = try await send(.setSlotTagType, d)
        _ = try await send(.setSlotDataDefault, d)
        try await setEnabled(slot, sense, true)
    }

    func setNick(_ slot: Int, _ sense: Sense, _ name: String) async throws {
        let utf = Array(name.utf8)
        guard utf.count <= 32 else { throw ClientError.status(0x60) }
        _ = try await send(.setSlotTagNick, Data([UInt8(slot), sense.rawValue] + utf))
        try await saveSlots()
    }

    func saveSlots() async throws { _ = try await send(.slotDataConfigSave) }

    func setReaderMode(_ reader: Bool) async throws {
        _ = try await send(.changeDeviceMode, Data([reader ? 1 : 0]))
    }

    /// true = reader mode, false = tag/emulation mode
    func getDeviceMode() async throws -> Bool {
        let r = try await send(.getDeviceMode, ok: [Status.success])
        guard let b = r.data.first else { throw ClientError.badReply }
        return b != 0
    }

    /// Single-tag scan (firmware cmd_processor_hf14a_scan / pcd_14a_reader_scan_auto)
    /// -- gives up the moment more than one tag answers a collision. Field
    /// order: uidlen | uid | atqa(2) | sak | atslen | ats.
    func scanHF14A() async throws -> [HF14ATag] {
        try await setReaderMode(true)
        let d = [UInt8](try await send(.hf14aScan, ok: [Status.hfOK]).data)
        var tags: [HF14ATag] = []
        var i = 0
        while i < d.count {
            let n = Int(d[i])
            guard i + 1 + n + 4 <= d.count else { throw ClientError.badReply }
            let a = i + 1 + n
            let atsLen = Int(d[a + 3])
            guard a + 4 + atsLen <= d.count else { throw ClientError.badReply }
            tags.append(HF14ATag(uid: Data(d[(i + 1)..<a]), atqa: Data(d[a..<(a + 2)]),
                                 sak: d[a + 2], ats: Data(d[(a + 4)..<(a + 4 + atsLen)])))
            i = a + 4 + atsLen
        }
        return tags
    }

    /// Multi-tag ISO14443-A anticollision enumeration (firmware
    /// cmd_processor_hf14a_enum / pcd_14a_reader_enum_tags, HF14A_ENUM =
    /// 2028) -- resolves bit-level UID collisions instead of giving up like
    /// hf14aScan does, up to HF14A_ENUM_MAXTAGS (8). This is a genuinely
    /// different firmware command from hf14aScan, not a repeated single
    /// scan -- matches Sailfish's "Enum Tags" (ble.hf14aEnum(true)).
    ///
    /// wantInfo requests each tag's own ATQA/ATS too (an extra isolating
    /// select/HLTA/WUPA dance per tag server-side) -- without it every
    /// card's atqa comes back 00 00 and ats empty.
    ///
    /// payload: count(1) flags(1) [uidlen(1) uid(uidlen) sak(1) atqa(2)
    /// atslen(1) ats(atslen)] * count -- NOTE the field order here (sak
    /// BEFORE atqa) is the reverse of hf14aScan's (uid|atqa|sak|ats) --
    /// confirmed against both chameleonble.cpp's HF14A_ENUM decode (which
    /// calls this out explicitly: "don't merge these cases") and
    /// cmd_processor_hf14a_enum's payload-building loop in app_cmd.c.
    func hf14aEnum(wantInfo: Bool) async throws -> [HF14ATag] {
        try await setReaderMode(true)
        let d = [UInt8](try await send(.hf14aEnum, Data([wantInfo ? 1 : 0]), ok: [Status.hfOK]).data)
        guard d.count >= 2 else { throw ClientError.badReply }
        let count = Int(d[0])
        // d[1] is the flags byte (HF14A_ENUM_TRUNCATED / _UNSTABLE) -- Sailfish's
        // own onHf14aEnumResult ignores it too, so it's read past but not surfaced.
        var tags: [HF14ATag] = []
        var i = 2
        for _ in 0..<count {
            guard i + 1 <= d.count else { throw ClientError.badReply }
            let n = Int(d[i])
            guard i + 1 + n + 3 <= d.count else { throw ClientError.badReply }
            let uid = Data(d[(i + 1)..<(i + 1 + n)])
            let sak = d[i + 1 + n]
            let atqa = Data(d[(i + 2 + n)..<(i + 4 + n)])
            let atsLenIdx = i + 4 + n
            guard atsLenIdx < d.count else { throw ClientError.badReply }
            let atsLen = Int(d[atsLenIdx])
            guard atsLenIdx + 1 + atsLen <= d.count else { throw ClientError.badReply }
            let ats = Data(d[(atsLenIdx + 1)..<(atsLenIdx + 1 + atsLen)])
            tags.append(HF14ATag(uid: uid, atqa: atqa, sak: sak, ats: ats))
            i = atsLenIdx + 1 + atsLen
        }
        return tags
    }
}
