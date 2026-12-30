import Foundation

public struct DeviceInfo: Equatable {
    public var version = "", git = "", chipID = "", model = ""
    public var millivolts = 0, percent = 0
    public init() {}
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

    // active slot; reply may carry a 2-byte tag type prefix
    func em410xEmuID() async throws -> Data {
        let d = try await send(.em410xGetEmuID).data
        return d.count == 7 || d.count == 15 ? Data(d.dropFirst(2)) : d
    }

    func setEM410xEmuID(_ id: Data) async throws {
        _ = try await send(.em410xSetEmuID, id)
        try await saveSlots()
    }

    func setReaderMode(_ reader: Bool) async throws {
        _ = try await send(.changeDeviceMode, Data([reader ? 1 : 0]))
    }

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

    func scanEM410x() async throws -> (type: UInt16, id: Data) {
        try await setReaderMode(true)
        let d = [UInt8](try await send(.em410xScan, ok: [Status.lfOK]).data)
        guard d.count >= 7 else { throw ClientError.badReply }
        return (UInt16(d[0]) << 8 | UInt16(d[1]), Data(d.dropFirst(2)))
    }

    func scanViking() async throws -> Data {
        try await setReaderMode(true)
        return try await send(.vikingScan, ok: [Status.lfOK]).data
    }

    // format[1] fc[4] cn_hi[1] cn_lo[4] il[1] oem[2]
    func scanHIDProx() async throws -> (format: Int, fc: UInt32, cn: UInt64) {
        try await setReaderMode(true)
        let d = [UInt8](try await send(.hidProxScan, Data([0]), ok: [Status.lfOK]).data)
        guard d.count >= 13 else { throw ClientError.badReply }
        let fc = d[1..<5].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let cn = d[5..<10].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return (Int(d[0]), fc, cn)
    }
}
