import Foundation

// MARK: - Logic analyser (Phreakbyte-only: DATA_CMD_LOGIC_ARM/READ/STOP/SPI_READ)
//
// Captures internal signal edges (HF chip-select, field LED, LF comparator
// output) and an RC522 SPI register-access log, all confirmed against current
// upstream firmware/application/src/{logic_analyzer.c,logic_analyzer.h} and
// firmware/common/logic_hook.h. No extra hardware needed — these are internal
// nets, not external logic-analyser probes.

public enum LogicSource: UInt8, CaseIterable, Sendable {
    case hfCS = 0x00, fieldLED = 0x01, spi = 0x02, lfOA = 0x03
    public var displayName: String {
        switch self {
        case .hfCS: return "HF CS"
        case .fieldLED: return "Field LED"
        case .spi: return "SPI"
        case .lfOA: return "LF OA"
        }
    }
}

public struct LogicEvent: Equatable {
    public let ts: UInt32       // ticks since arm (wraps at u32; see unwrap in LogicReadAllResult)
    public let level: Bool
    public let channel: UInt8
}

public struct LogicInfo: Equatable {
    public let running, overflow: Bool
    public let initLevels: UInt8
    public let count, calls: UInt16
}

public struct LogicStopInfo: Equatable {
    public let overflow: Bool
    public let count, calls: UInt16
    public let cc: [UInt32]   // last PPI capture per channel, 0 = none
}

public struct SpiEntry: Equatable {
    public let ts: UInt32
    public let isRead, isBurst: Bool
    public let reg: UInt8
    public let len: UInt8        // true length (burst) or 1 (single)
    public let data: Data        // may be shorter than len for a truncated burst
    public let repeatCount: UInt8 // single-value reads folded in (QML's e.rep)
}

extension Client {
    /// Arms the analyser on up to 4 named internal nets, 16 MHz / 2^prescaler tick
    /// rate, optionally coalescing edges closer than mergeTicks (debounce).
    /// Returns the initial level of each selected channel (bit i = channel i)
    /// and the resulting tick rate in Hz.
    public func logicArm(sources: [LogicSource], prescaler: UInt8, mergeTicks: UInt16 = 0) async throws -> (initLevels: UInt8, tickHz: UInt32) {
        guard !sources.isEmpty, sources.count <= 4 else { throw ClientError.badReply }
        var payload: [UInt8] = [prescaler, UInt8(sources.count)] + sources.map(\.rawValue)
        if mergeTicks != 0 { payload += be16(mergeTicks) }
        let d = [UInt8](try await send(.logicArm, Data(payload)).data)
        guard d.count >= 5 else { throw ClientError.badReply }
        let tickHz = (UInt32(d[1]) << 24) | (UInt32(d[2]) << 16) | (UInt32(d[3]) << 8) | UInt32(d[4])
        return (d[0], tickHz)
    }

    public func logicStop() async throws -> LogicStopInfo {
        let d = [UInt8](try await send(.logicStop, Data()).data)
        guard d.count >= 5 else { throw ClientError.badReply }
        let count = (UInt16(d[1]) << 8) | UInt16(d[2])
        let calls = (UInt16(d[3]) << 8) | UInt16(d[4])
        var cc: [UInt32] = []
        var o = 5
        while o + 4 <= d.count {
            cc.append((UInt32(d[o]) << 24) | (UInt32(d[o+1]) << 16) | (UInt32(d[o+2]) << 8) | UInt32(d[o+3]))
            o += 4
        }
        return LogicStopInfo(overflow: d[0] != 0, count: count, calls: calls, cc: cc)
    }

    /// offset/count 0 probes current state without fetching events (matches the
    /// Sailfish app's probe() on page open). The firmware caps count at 96/call.
    public func logicRead(offset: UInt16, count: UInt16) async throws -> (info: LogicInfo, events: [LogicEvent]) {
        let payload = be16(offset) + be16(count)
        let d = [UInt8](try await send(.logicRead, Data(payload)).data)
        guard d.count >= 5 else { throw ClientError.badReply }
        let total = (UInt16(d[3]) << 8) | UInt16(d[4])
        let info = LogicInfo(running: d[0] != 0, overflow: d[1] != 0, initLevels: d[2], count: total, calls: 0)
        var events: [LogicEvent] = []
        var o = 5
        while o + 5 <= d.count {
            let ts = (UInt32(d[o]) << 24) | (UInt32(d[o+1]) << 16) | (UInt32(d[o+2]) << 8) | UInt32(d[o+3])
            let lc = d[o+4]
            events.append(LogicEvent(ts: ts, level: lc & 0x80 != 0, channel: lc & 0x7F))
            o += 5
        }
        return (info, events)
    }

    /// Pages through logicRead() (96 events/call, up to 1024 total) until the
    /// device reports no more are available.
    public func logicReadAll() async throws -> (info: LogicInfo, events: [LogicEvent]) {
        var all: [LogicEvent] = []
        var info = try await logicRead(offset: 0, count: 0).info
        while all.count < Int(info.count) {
            let (i, page) = try await logicRead(offset: UInt16(all.count), count: 96)
            info = i
            if page.isEmpty { break }
            all += page
        }
        return (info, all)
    }

    /// Single read of the RC522 SPI register-access log (matches the Sailfish
    /// app: one shot, up to 480 bytes — no further pagination).
    public func logicSpiRead(offset: UInt16, count: UInt16) async throws -> (overflow: Bool, drops: UInt16, total: UInt16, entries: [SpiEntry]) {
        let payload = be16(offset) + be16(count)
        let d = [UInt8](try await send(.logicSpiRead, Data(payload)).data)
        guard d.count >= 5 else { throw ClientError.badReply }
        let drops = (UInt16(d[1]) << 8) | UInt16(d[2])
        let total = (UInt16(d[3]) << 8) | UInt16(d[4])
        return (d[0] != 0, drops, total, Self.parseSpiLog(Data(d[5...])))
    }

    /// Parses the packed SPI log format (ts u32 BE, hdr byte, then a single
    /// value+repeat-count or a burst length+data), mirroring the Sailfish
    /// app's parseSpi()/cli_hw_logic.py. Stops at the first incomplete entry.
    static func parseSpiLog(_ d: Data) -> [SpiEntry] {
        let b = [UInt8](d)
        var out: [SpiEntry] = []
        var i = 0
        while i + 5 <= b.count {
            let ts = (UInt32(b[i]) << 24) | (UInt32(b[i+1]) << 16) | (UInt32(b[i+2]) << 8) | UInt32(b[i+3])
            let hdr = b[i+4]
            let isRead = hdr & 0x80 != 0, isBurst = hdr & 0x40 != 0, reg = hdr & 0x3F
            if isBurst {
                guard i + 6 <= b.count else { break }
                let len = b[i+5]
                let n = min(Int(len), 24)
                guard i + 6 + n <= b.count else { break }
                out.append(SpiEntry(ts: ts, isRead: isRead, isBurst: true, reg: reg, len: len,
                                     data: Data(b[(i+6)..<(i+6+n)]), repeatCount: 0))
                i += 6 + n
            } else {
                guard i + 7 <= b.count else { break }
                out.append(SpiEntry(ts: ts, isRead: isRead, isBurst: false, reg: reg, len: 1,
                                     data: Data([b[i+5]]), repeatCount: b[i+6]))
                i += 7
            }
        }
        return out
    }
}

/// RC522 register names, for SPI log display — mirrors the Sailfish app's
/// rc522Regs/rc522Cmds tables (qml/pages/LogicPage.qml).
public enum RC522 {
    public static let registerNames: [UInt8: String] = [
        0x00: "RFU00", 0x01: "CommandReg", 0x02: "ComIEnReg", 0x03: "DivlEnReg", 0x04: "ComIrqReg",
        0x05: "DivIrqReg", 0x06: "ErrorReg", 0x07: "Status1Reg", 0x08: "Status2Reg", 0x09: "FIFODataReg",
        0x0A: "FIFOLevelReg", 0x0B: "WaterLevelReg", 0x0C: "Control522Reg", 0x0D: "BitFramingReg",
        0x0E: "CollReg", 0x11: "ModeReg", 0x12: "TxModeReg", 0x13: "RxModeReg", 0x14: "TxControlReg",
        0x15: "TxAutoReg", 0x16: "TxSelReg", 0x17: "RxSelReg", 0x18: "RxThresholdReg", 0x19: "DemodReg",
        0x1C: "MfTxReg", 0x1D: "MfRxReg", 0x1F: "SerialSpeedReg", 0x21: "CRCResultRegM", 0x22: "CRCResultRegL",
        0x24: "ModWidthReg", 0x26: "RFCfgReg", 0x27: "GsNReg", 0x28: "CWGsCfgReg", 0x29: "ModGsCfgReg",
        0x2A: "TModeReg", 0x2B: "TPrescalerReg", 0x2C: "TReloadRegH", 0x2D: "TReloadRegL",
        0x2E: "TCounterValueRegH", 0x2F: "TCounterValueRegL", 0x31: "TestSel1Reg", 0x32: "TestSel2Reg",
        0x33: "TestPinEnReg", 0x34: "TestPinValueReg", 0x35: "TestBusReg", 0x36: "AutoTestReg",
        0x37: "VersionReg", 0x38: "AnalogTestReg", 0x39: "TestDAC1Reg", 0x3A: "TestDAC2Reg", 0x3B: "TestADCReg",
    ]
    public static let commandNames: [UInt8: String] = [
        0x00: "Idle", 0x03: "CalcCRC", 0x04: "Transmit", 0x08: "Receive",
        0x0C: "Transceive", 0x0E: "Authent", 0x0F: "SoftReset",
    ]
    public static func registerName(_ r: UInt8) -> String { registerNames[r] ?? String(format: "reg%02X", r) }
}
