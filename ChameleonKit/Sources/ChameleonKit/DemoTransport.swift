import Foundation

// offline device for the commands used so far
@MainActor
public final class DemoTransport: Transport {
    public var onReceive: ((Data) -> Void)?
    private var parser = FrameParser()
    private var active = 0
    private var slots = (0..<8).map { Slot(id: $0) }
    private var emID = Data([0xDE, 0xAD, 0xBE, 0xEF, 0x88])

    public init() {
        slots[0] = Slot(id: 0, hfType: 1001, lfType: 100, hfEnabled: true, lfEnabled: true,
                        hfNick: "Office", lfNick: "Garage")
    }

    public func write(_ data: Data) {
        for f in parser.feed(data) {
            let r = reply(f)
            Task { @MainActor [weak self] in self?.onReceive?(r.encoded) }
        }
    }

    private func reply(_ f: Frame) -> Frame {
        let d = [UInt8](f.data)
        func ok(_ b: [UInt8] = [], _ s: UInt16 = Status.success) -> Frame {
            Frame(command: f.command, status: s, data: Data(b))
        }
        let i = Int(d.first ?? 0) & 7
        guard let cmd = Cmd(rawValue: f.command) else { return ok() }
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
        case .em410xGetEmuID: return ok(be16(100) + Array(emID))
        case .em410xSetEmuID: emID = f.data
        case .hf14aScan:
            return ok([4, 0xDE, 0xAD, 0xBE, 0xEF, 0x04, 0x00, 0x08, 0], Status.hfOK)
        case .em410xScan: return ok(be16(100) + Array(emID), Status.lfOK)
        case .vikingScan: return ok([0xDE, 0xAD, 0xBE, 0xEF], Status.lfOK)
        case .hidProxScan: return ok([1, 0, 0, 0, 1, 0, 0, 0, 0, 42, 0, 0, 0], Status.lfOK)
        default: break
        }
        return ok()
    }
}
