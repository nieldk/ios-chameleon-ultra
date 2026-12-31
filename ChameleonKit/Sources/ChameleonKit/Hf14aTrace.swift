import Foundation

// MARK: - ISO14443A frame decode / PM3 trace / nonce extraction / capabilities
// & settings decode. Ported from the Sailfish app's qml/pages/AdvancedPage.qml
// (decodeHf14aFrame, decodeStatusWord, parseHf14aSniff, extractSniffNonces,
// encodePm3Trace/decodePm3Trace, decodeCapabilities) --
// pure data transforms, so the JS is translated directly rather than
// reinvented; only the frame-buffer source differs (ChameleonKit's own
// hf14aSniff/hf14aAuthTrace instead of Qt's BLE signal plumbing).

public struct Hf14aFrame: Sendable, Identifiable {
    public let id = UUID()
    public let isTx: Bool          // true = card -> reader
    public let bytes: Data
    public let decoded: String
    public let bitCount: Int
}

public struct Hf14aNonce: Sendable, Identifiable {
    public let id = UUID()
    public let uid: String
    public let block: Int
    public let keyType: String     // "A" or "B"
    public let nt, nr, ar, at: String
}

// MARK: - Frame buffer parsing (hf14aSniff / hf14aAuthTrace wire format)

/// [BE16 bit-count header (bit15 = isTx)] [ceil(bits/8) data bytes] repeated.
/// ISO14443A parity bits are stripped (LSB-first) when bitCount % 9 == 0.
public func parseHf14aFrameBuffer(_ data: Data) -> [Hf14aFrame] {
    let buf = [UInt8](data)
    var frames: [Hf14aFrame] = []
    var pos = 0
    while pos + 2 <= buf.count {
        let hdr = (Int(buf[pos]) << 8) | Int(buf[pos + 1])
        let isTx = (hdr & 0x8000) != 0
        let bits = hdr & 0x7FFF
        if bits == 0 { break }
        pos += 2
        let nBytes = (bits + 7) / 8
        guard pos + nBytes <= buf.count else { break }
        var raw = Array(buf[pos..<(pos + nBytes)])
        pos += nBytes

        var stripped = raw
        if bits >= 8, bits % 9 == 0 {
            let n = bits / 9
            var allBits: [UInt8] = []
            for byte in raw { for bit in 0..<8 { allBits.append((byte >> bit) & 1) } }
            stripped = []
            for nb in 0..<n {
                var v: UInt8 = 0
                for bp in 0..<8 { v |= allBits[nb * 9 + bp] << bp }
                stripped.append(v)
            }
        }
        raw = stripped
        let decoded = decodeHf14aFrame(raw, bits: bits, isTx: isTx)
        frames.append(Hf14aFrame(isTx: isTx, bytes: Data(raw), decoded: decoded, bitCount: bits))
    }
    return frames
}

private let sakTypeMap: [UInt8: String] = [
    0: "MIFARE Ultralight / NTAG 2xx", 8: "MIFARE Classic 1K | Plus SE 1K | Plus S 2K | Plus X 2K",
    9: "MIFARE Mini 0.3K", 16: "MIFARE Plus 2K", 17: "MIFARE Plus 4K",
    24: "MIFARE Classic 4K | Plus S 4K | Plus X 4K", 25: "MIFARE Classic 2K",
    32: "MIFARE Plus EV1/EV2 | DESFire EV1/EV2/EV3 | NTAG 4xx",
    40: "SmartMX with MIFARE Classic 1K", 56: "SmartMX with MIFARE Classic 4K",
]

public func decodeHf14aFrame(_ bytes: [UInt8], bits: Int, isTx: Bool) -> String {
    func hx(_ b: UInt8) -> String { String(format: "%02X", b) }
    func hx4(_ bs: [UInt8]) -> String { bs.map(hx).joined() }
    guard let b0 = bytes.first else { return "" }

    if bits == 7 {
        if b0 == 0x26 { return "REQA" }
        if b0 == 0x52 { return "WUPA" }
        return "short(0x\(String(b0, radix: 16)))"
    }
    if bytes.count == 1, b0 == 0x00 { return "RF field / noise" }

    if isTx {
        if bytes.count == 2, bits == 16 {
            let atqa = (Int(bytes[1]) << 8) | Int(b0)
            let uidSize = (b0 >> 6) & 0x03
            let names = ["single (4B)", "double (7B)", "triple (10B)", "RFU"]
            return "ATQA = 0x\(String(format: "%04X", atqa))  UID size: \(names[Int(uidSize)])"
        }
        if bytes.count == 5 {
            let bcc = bytes[0] ^ bytes[1] ^ bytes[2] ^ bytes[3]
            let ok = bcc == bytes[4]
            return "ANTICOLL response  UID=\(hx4(Array(bytes[0..<4])))  BCC=0x\(hx(bytes[4]))" + (ok ? " (OK)" : " (FAIL -- non-std/magic card?)")
        }
        if bits == 8 || (bytes.count == 3 && bits == 24) {
            let sakType = sakTypeMap[b0] ?? "non-standard (0x\(hx(b0))) -- magic/proprietary?"
            return "SAK = 0x\(hx(b0))  [\(sakType)]"
        }
        if bits == 32 || bytes.count == 4 {
            return "AUTH: NT (card nonce) = \(hx4(Array(bytes[0..<4])))"
        }
        if Int(b0) == bytes.count, bytes.count >= 2 {
            return "ATS  TL=\(b0)  T0=0x\(String(bytes[1], radix: 16).uppercased())"
        }
        if (b0 & 0xC0) == 0x00 { return "[I-block\((b0 & 0x10) != 0 ? " chained" : "")]" }
        if bytes.count <= 3, (b0 & 0xF6) == 0xA2 { return (b0 & 0x10) != 0 ? "[R(NAK)]" : "[R(ACK)]" }
        if b0 == 0xC2 || b0 == 0xC3 { return "[S(DESELECT)]" }
        if b0 == 0xF2 || b0 == 0xF3 { return "[S(WTX)]" }
        if bytes.count >= 2 {
            let swA = bytes[bytes.count - 2], swB = bytes[bytes.count - 1]
            let label = decodeStatusWord(swA, swB)
            if !label.isEmpty { return "SW \(hx(swA)) \(hx(swB))  \(label)" }
        }
        return "[?]"
    }

    // reader -> card
    if b0 == 0x93 || b0 == 0x95 || b0 == 0x97 {
        let cl = b0 == 0x93 ? 1 : b0 == 0x95 ? 2 : 3
        if bytes.count > 1, bytes[1] == 0x70, bytes.count >= 6 {
            return "SELECT CL\(cl)  UID=\(bytes[2..<6].map(hx).joined(separator: " "))"
        }
        let nvb = bytes.count > 1 ? "  NVB=0x\(hx(bytes[1]))" : ""
        return "ANTICOLL CL\(cl)\(nvb)"
    }
    if bytes.count == 2, b0 == 0x20 { return "ANTICOLL (NVB=0x20, cmd byte omitted by tracer)" }
    if bytes.count == 7 || bytes.count == 9 {
        let xb = bytes[0] ^ bytes[1] ^ bytes[2] ^ bytes[3]
        if xb == bytes[4] { return "SELECT (cmd omitted)  UID=\(hx4(Array(bytes[0..<4])))  BCC=OK" }
    }
    if b0 == 0x50 { return "HALT" }
    if b0 == 0xE0, bytes.count >= 2 { return "RATS  FSDI=\((bytes[1] >> 4) & 0xF) CID=\(bytes[1] & 0xF)" }
    if (b0 == 0x60 || b0 == 0x61), bytes.count >= 2 {
        let blk = bytes[1]
        return "MIFARE Classic AUTH Key\(b0 == 0x60 ? "A" : "B") block=0x\(hx(blk)) (\(blk))"
    }
    if bytes.count == 8 {
        return "AUTH continuation: NR||AR (enc)  NR=\(hx4(Array(bytes[0..<4])))  AR=\(hx4(Array(bytes[4..<8])))"
    }
    if b0 == 0x30, bytes.count >= 2 { return "MFC READ  block=\(bytes[1])" }
    if b0 == 0xA0, bytes.count >= 2 { return "MFC WRITE  block=\(bytes[1])" }
    if b0 == 0x40 { return "MAGIC WUPC1" }
    if b0 == 0x43 { return "MAGIC WUPC2" }
    if b0 == 0x41 { return "MAGIC WIPE" }
    if bytes.count <= 3, (b0 & 0xF6) == 0xA2 { return (b0 & 0x10) != 0 ? "[R(NAK)]" : "[R(ACK)]" }
    if b0 == 0xC2 || b0 == 0xC3 { return "[S(DESELECT)]" }
    if b0 == 0xF2 || b0 == 0xF3 { return "[S(WTX)]" }
    if bytes.count >= 4, (b0 == 0x00 || b0 == 0x80 || b0 == 0x90) {
        let ins = bytes[1]
        let insNames: [UInt8: String] = [
            0xA4: "SELECT FILE", 0xB0: "READ BINARY", 0xB2: "READ RECORD", 0x84: "GET CHALLENGE",
            0x82: "EXT AUTH", 0x80: "GET PROCESSING OPTIONS", 0xCA: "GET DATA", 0x20: "VERIFY PIN",
            0xAE: "GENERATE AC", 0x88: "INTERNAL AUTH", 0x70: "MANAGE CHANNEL", 0xA8: "GPO",
        ]
        if let name = insNames[ins] { return "APDU  \(name)" }
        return "APDU  CLA=\(hx(b0)) INS=\(hx(ins))"
    }
    if (b0 & 0xC0) == 0x00 { return "[I-block\((b0 & 0x10) != 0 ? " chained" : "")]" }
    return "[?]"
}

private let swExact: [UInt16: String] = [
    0x9000: "OK", 0x6100: "Response bytes available", 0x6283: "File deactivated", 0x6300: "Auth failed",
    0x6400: "No changes", 0x6581: "Memory failure", 0x6700: "Wrong length",
    0x6881: "Logical channel not supported", 0x6882: "Secure messaging not supported",
    0x6900: "Command not allowed", 0x6981: "Command incompatible with file structure",
    0x6982: "Security status not satisfied", 0x6983: "Auth method blocked",
    0x6984: "Referenced data invalidated", 0x6985: "Conditions of use not satisfied",
    0x6986: "Command not allowed -- no EF selected", 0x6A00: "Wrong parameters P1-P2",
    0x6A80: "Incorrect data in command", 0x6A81: "Function not supported", 0x6A82: "File not found",
    0x6A83: "Record not found", 0x6A84: "Not enough memory", 0x6A85: "Lc inconsistent with TLV",
    0x6A86: "Incorrect parameters P1-P2", 0x6A87: "Lc inconsistent with P1-P2",
    0x6A88: "Referenced data not found", 0x6B00: "Wrong parameters P1-P2", 0x6C00: "Wrong Le",
    0x6D00: "Instruction not supported", 0x6E00: "Class not supported", 0x6F00: "Unknown error",
]
public func decodeStatusWord(_ sw1: UInt8, _ sw2: UInt8) -> String {
    let key = (UInt16(sw1) << 8) | UInt16(sw2)
    if let s = swExact[key] { return s }
    switch sw1 {
    case 0x61: return "Response bytes available: \(sw2)"
    case 0x62: return "Warning -- no info change: \(String(sw2, radix: 16).uppercased())"
    case 0x63: return "Warning -- state changed: \(String(sw2, radix: 16).uppercased())"
    case 0x64: return "Execution error"
    case 0x65: return "Execution error -- state changed"
    case 0x67: return "Wrong length Lc/Le"
    case 0x68: return "Command not supported in context"
    case 0x69: return "Command not allowed"
    case 0x6A: return "Wrong parameters"
    case 0x6C: return "Wrong Le: use \(sw2)"
    case 0x90: return "OK"
    case 0x91: return "Proprietary OK"
    default: return ""
    }
}

/// MIFARE Classic auth nonces (AUTH/NT/NR||AR/AT) from a decoded frame list,
/// with UID picked up from the preceding SELECT anticoll response.
public func extractHf14aNonces(_ frames: [Hf14aFrame]) -> [Hf14aNonce] {
    var nonces: [Hf14aNonce] = []
    var currentUid = ""
    var i = 0
    func hexBytes(_ f: Hf14aFrame) -> String { f.bytes.hex }
    while i < frames.count {
        let f = frames[i]
        if f.isTx, let r = f.decoded.range(of: "UID=") {
            let hexPart = f.decoded[r.upperBound...].prefix(while: { $0.isHexDigit })
            if !hexPart.isEmpty { currentUid = String(hexPart).uppercased() }
        }
        if !f.isTx, f.decoded.hasPrefix("MIFARE Classic AUTH Key") {
            let authBytes = hexBytes(f)
            if authBytes.count >= 4 {
                let cmd = UInt8(authBytes.prefix(2), radix: 16) ?? 0
                let keyType = cmd == 0x60 ? "A" : "B"
                let block = Int(authBytes.dropFirst(2).prefix(2), radix: 16) ?? 0
                if i + 1 < frames.count, frames[i + 1].isTx {
                    let nt = hexBytes(frames[i + 1])
                    if nt.count == 8, i + 2 < frames.count, !frames[i + 2].isTx {
                        let nrar = hexBytes(frames[i + 2])
                        if nrar.count == 16 {
                            var at = ""
                            if i + 3 < frames.count, frames[i + 3].isTx {
                                let a = hexBytes(frames[i + 3])
                                if a.count == 8 { at = a.uppercased() }
                            }
                            nonces.append(Hf14aNonce(
                                uid: currentUid, block: block, keyType: keyType,
                                nt: nt.uppercased(), nr: String(nrar.prefix(8)).uppercased(),
                                ar: String(nrar.dropFirst(8)).uppercased(), at: at))
                            i += at.isEmpty ? 3 : 4
                            continue
                        }
                    }
                }
            }
        }
        i += 1
    }
    return nonces
}

// MARK: - PM3 binary trace format (timestamp(4LE) duration(2LE) len_flags(2LE) data parity)

/// Encodes frames (13.56 MHz carrier ticks: 1 bit at 106 kbps = 128 ticks).
public func encodePm3Trace(_ frames: [Hf14aFrame]) -> Data {
    var out = Data()
    var ts: UInt32 = 0
    for f in frames {
        let n = f.bytes.count
        let szBits = f.bitCount > 0 ? f.bitCount : n * 8
        let duration = min(UInt32(szBits) * 128, 0xFFFF)
        let parBytes = (n + 7) / 8
        out.append(contentsOf: withUnsafeBytes(of: ts.littleEndian) { Array($0) })
        out.append(contentsOf: withUnsafeBytes(of: UInt16(duration).littleEndian) { Array($0) })
        let lenFlags = UInt16(n) | (f.isTx ? 0x8000 : 0)
        out.append(contentsOf: withUnsafeBytes(of: lenFlags.littleEndian) { Array($0) })
        out.append(f.bytes)
        out.append(Data(repeating: 0, count: parBytes))
        ts += duration + 20
    }
    return out
}

/// Decodes a PM3 binary trace (ours or the real pm3 tool's own). szBits is
/// recovered from the duration field (128 ticks/bit), falling back to n*8
/// when the duration looks like an inter-frame gap rather than a frame
/// duration (guards against PM3 storing it differently for card replies).
public func decodePm3Trace(_ data: Data) -> [Hf14aFrame] {
    let b = [UInt8](data)
    var frames: [Hf14aFrame] = []
    var pos = 0
    while pos + 8 <= b.count {
        pos += 4   // timestamp, unused
        let duration = Int(b[pos]) | (Int(b[pos + 1]) << 8); pos += 2
        let lenFlags = Int(b[pos]) | (Int(b[pos + 1]) << 8); pos += 2
        let isTx = (lenFlags & 0x8000) != 0
        let n = lenFlags & 0x7FFF
        guard n > 0, n <= 512, pos + n <= b.count else { break }
        let data0 = Array(b[pos..<(pos + n)])
        pos += n
        pos += (n + 7) / 8   // skip parity
        let szBitsFromDur = Int((Double(duration) / 128.0).rounded())
        let plausible = szBitsFromDur > 0 && szBitsFromDur <= n * 8 && szBitsFromDur >= n * 2
        let szBits = plausible ? szBitsFromDur : n * 8
        let decoded = decodeHf14aFrame(data0, bits: szBits, isTx: isTx)
        frames.append(Hf14aFrame(isTx: isTx, bytes: Data(data0), decoded: decoded, bitCount: szBits))
    }
    return frames
}

// MARK: - Standalone auth-trace session buffer
// [session_num(1)][status(1)][trace_len(2 LE)][trace bytes (hf14aSniff format)]

public struct StandaloneAuthTraceSession: Sendable, Identifiable {
    public let id = UUID()
    public let num: Int
    public let status: Int
    public let frames: [Hf14aFrame]
}
public func parseStandaloneAuthTraceBuffer(_ data: Data) -> [StandaloneAuthTraceSession] {
    let b = [UInt8](data)
    var sessions: [StandaloneAuthTraceSession] = []
    var i = 0
    while i + 4 <= b.count {
        let num = Int(b[i]), status = Int(b[i + 1])
        let len = Int(b[i + 2]) | (Int(b[i + 3]) << 8)
        i += 4
        guard i + len <= b.count else { break }
        let frames = len > 0 ? parseHf14aFrameBuffer(Data(b[i..<(i + len)])) : []
        sessions.append(StandaloneAuthTraceSession(num: num, status: status, frames: frames))
        i += len
    }
    return sessions
}

// MARK: - Device capabilities / settings decode

private let commandNames: [Int: String] = [
    1000: "Get App Version", 1001: "Change Device Mode", 1002: "Get Device Mode",
    1003: "Set Active Slot", 1004: "Set Slot Tag Type", 1005: "Set Slot Data Default",
    1006: "Set Slot Enable", 1007: "Set Slot Tag Nick", 1008: "Get Slot Tag Nick",
    1009: "Slot Data Config Save", 1010: "Enter Bootloader", 1011: "Get Device Chip ID",
    1012: "Get Device Address", 1013: "Save Settings", 1014: "Reset Settings",
    1015: "Set Animation Mode", 1016: "Get Animation Mode", 1017: "Get Git Version",
    1018: "Get Active Slot", 1019: "Get Slot Info", 1020: "Wipe FDS",
    1021: "Delete Slot Tag Nick", 1023: "Get Enabled Slots", 1024: "Delete Slot Sense Type",
    1025: "Get Battery Info", 1026: "Get Button Press Config", 1027: "Set Button Press Config",
    1028: "Get Long Button Press Config", 1029: "Set Long Button Press Config", 1030: "Set BLE Pairing Key",
    1031: "Get BLE Pairing Key", 1032: "Delete All BLE Bonds", 1033: "Get Device Model",
    1034: "Get Device Settings", 1035: "Get Device Capabilities", 1036: "Get BLE Pairing Enable",
    1037: "Set BLE Pairing Enable", 1038: "Get All Slot Nicks", 1039: "Get Sleep Timeout",
    1040: "Set Sleep Timeout", 1043: "Get Battery Info Ex",
    1063: "Get BLE Name", 1068: "Set BLE Name", 1069: "Reset Device",
    1046: "Get DFU App Version", 1047: "Log Get Status", 1048: "Log Set Level",
    1049: "Log Read", 1050: "Log Clear", 1051: "BL Stage Begin",
    1052: "BL Stage Data", 1053: "BL Stage Commit", 1054: "Get DFU Settings Version",
    1055: "Set DFU Settings Version", 1056: "BL Stage Commit Raw", 1057: "BL Info", 1058: "FDS List",
    1059: "FDS Read", 1060: "U2F Set Attestation", 1061: "Get Bootloader Version", 1062: "Get Free Memory",
    1064: "Get LF Xtal Trim", 1065: "Set LF Xtal Trim", 1066: "BLE Bench", 1067: "Enter Flasher",
    2000: "HF14A Scan", 2001: "MF1 Detect Support", 2002: "MF1 Detect PRNG",
    2003: "MF1 Static Nested Acquire", 2004: "MF1 Darkside Acquire", 2005: "MF1 Detect NT Dist",
    2006: "MF1 Nested Acquire", 2007: "MF1 Auth One Key Block", 2008: "MF1 Read One Block",
    2009: "MF1 Write One Block", 2010: "HF14A Raw", 2011: "MF1 Manipulate Value Block",
    2012: "MF1 Check Keys Of Sectors", 2013: "MF1 Hardnested Acquire", 2014: "MF1 Enc Nested Acquire",
    2015: "MF1 Check Keys On Block", 2016: "HF14A Scan Keep", 2017: "HF14A Auth Trace",
    2020: "HF14A Sniff", 2100: "HF14A Set Field On",
    2023: "HF14A Passive Recv", 2024: "HF14B Scan", 2025: "ST25TB Scan", 2101: "HF14A Set Field Off",
    2200: "HF14A Get Config", 2201: "HF14A Set Config",
    3000: "EM410X Scan", 3001: "EM410X Write To T55xx", 3002: "HIDProx Scan",
    3003: "HIDProx Write To T55xx", 3004: "Viking Scan", 3005: "Viking Write To T55xx",
    3006: "EM410X Electra Write To T55xx", 3007: "Generic Read", 3008: "Corr Generic Read",
    3009: "ADC Generic Read", 3010: "ioProx Scan", 3011: "ioProx Write To T55xx",
    3012: "ioProx Decode Raw", 3013: "ioProx Compose ID", 3014: "PAC Scan",
    3015: "PAC Write To T55xx", 3016: "LF T55xx Write", 3017: "LF T55xx Read",
    3018: "IDTECK Write To T55xx", 3019: "Jablotron Scan", 3020: "Jablotron Write To T55xx",
    3021: "Pyramid Scan", 3022: "Paradox Scan", 3023: "Paradox Write To T55xx", 3024: "FDX-B Scan",
    3025: "FDX-B Write To T55xx", 3030: "EM4x05 Scan",
    3031: "LF Sniff", 3032: "EM4x05 Readsniff", 3033: "LF Search",
    3026: "Indala Scan", 3027: "Indala Write To T55xx", 3037: "Logic Arm", 3038: "Logic Read",
    3039: "Logic Stop", 3040: "Logic SPI Read", 4000: "MF1 Write Emu Block Data",
    4001: "HF14A Set Anti Coll Data", 4004: "MF1 Set Detection Enable", 4005: "MF1 Get Detection Count",
    4006: "MF1 Get Detection Log", 4007: "MF1 Get Detection Enable", 4008: "MF1 Read Emu Block Data",
    4009: "MF1 Get Emulator Config", 4010: "MF1 Get Gen1A Mode", 4011: "MF1 Set Gen1A Mode",
    4012: "MF1 Get Gen2 Mode", 4013: "MF1 Set Gen2 Mode", 4014: "MF1 Get Block Anti Coll Mode",
    4015: "MF1 Set Block Anti Coll Mode", 4016: "MF1 Get Write Mode", 4017: "MF1 Set Write Mode",
    4018: "HF14A Get Anti Coll Data", 4019: "MF0 NTAG Get UID Magic Mode", 4020: "MF0 NTAG Set UID Magic Mode",
    4021: "MF0 NTAG Read Emu Page Data", 4022: "MF0 NTAG Write Emu Page Data", 4023: "MF0 NTAG Get Version Data",
    4024: "MF0 NTAG Set Version Data", 4025: "MF0 NTAG Get Signature Data", 4026: "MF0 NTAG Set Signature Data",
    4027: "MF0 NTAG Get Counter Data", 4028: "MF0 NTAG Set Counter Data", 4029: "MF0 NTAG Reset Auth Cnt",
    4030: "MF0 NTAG Get Page Count", 4031: "MF0 NTAG Get Write Mode", 4032: "MF0 NTAG Set Write Mode",
    4033: "MF0 NTAG Set Detection Enable", 4034: "MF0 NTAG Get Detection Count", 4035: "MF0 NTAG Get Detection Log",
    4036: "MF0 NTAG Get Detection Enable", 4037: "MF0 NTAG Get Emulator Config", 4038: "MF1 Set Field Off Do Reset",
    4039: "MF1 Get Field Off Do Reset", 4040: "MF1 Get PRNG Type", 4041: "MF1 Set PRNG Type",
    4042: "SEOS Read Emu Data", 4043: "SEOS Write Emu Data", 4044: "SEOS Write Emu Keys",
    4047: "ST25TA Write NDEF",
    4048: "ST25TA Set Config", 4049: "MIFARE Plus Get Info", 4050: "MIFARE Plus Set Key",
    4051: "MF1 Magic Auth", 4052: "MIFARE Plus Commit Perso", 4053: "ST25TB Set Emu Data",
    4054: "ST25TB Get Emu Data", 4055: "ST25TA Get Info", 4056: "ST25TA Read NDEF",
    5000: "EM410X Set Emu ID", 5001: "EM410X Get Emu ID",
    5002: "HIDProx Set Emu ID", 5003: "HIDProx Get Emu ID", 5004: "Viking Set Emu ID",
    5005: "Viking Get Emu ID", 5006: "PAC Set Emu ID", 5007: "PAC Get Emu ID",
    5008: "ioProx Set Emu ID", 5009: "ioProx Get Emu ID", 5010: "Jablotron Set Emu ID",
    5011: "Jablotron Get Emu ID", 5012: "IDTECK Set Emu ID", 5013: "IDTECK Get Emu ID",
    5014: "Paradox Set Emu ID", 5015: "Paradox Get Emu ID", 5016: "Indala Set Emu ID",
    5017: "Indala Get Emu ID", 5022: "FDX-B Set Emu ID", 5023: "FDX-B Get Emu ID",
    6000: "T=CL APDU Recv", 6001: "T=CL APDU Send", 6002: "T=CL Set Anti Coll", 6003: "T=CL Static Resp",
    6004: "T=CL Reader APDU", 6005: "T=CL EMV Scan", 6006: "DESFire Set Credential",
    6007: "DESFire Get Credential", 6008: "DESFire Get Info", 6009: "DESFire Factory Blank",
    6011: "DESFire Get Stats", 6012: "DESFire Reader Auth ISO7816", 6013: "DESFire Reader Get Version",
    7000: "Standalone Get Mode", 7001: "Standalone Set Mode", 7002: "Standalone Get Config",
    7003: "Standalone Set Config", 7004: "Standalone Get Result", 7005: "Standalone Clear Result",
    7006: "Standalone Trigger", 7007: "Standalone Get Sizes", 7008: "Standalone Relay Diag",
    7009: "Standalone Disarm", 7010: "Standalone Canary Event", 7011: "Standalone Get Available",
    7012: "Standalone Get Result For", 7013: "Standalone Clear Result For", 7014: "Standalone Get Status",
]

/// Groups a GET_DEVICE_CAPABILITIES bitstream (one BE16 command id per
/// supported command) by command-number range, matching decodeCapabilities.
public func decodeCapabilities(_ data: Data) -> String {
    let order = ["Device", "HF Reader", "HF Emulator", "LF Reader", "LF Emulator", "ISO14443-4", "Standalone"]
    var groups: [String: [String]] = Dictionary(uniqueKeysWithValues: order.map { ($0, []) })
    let b = [UInt8](data)
    var i = 0
    while i + 1 < b.count {
        let cmd = (Int(b[i]) << 8) | Int(b[i + 1]); i += 2
        guard let name = commandNames[cmd] else { continue }
        switch cmd {
        case 7000...: groups["Standalone"]?.append(name)
        case 6000...: groups["ISO14443-4"]?.append(name)
        case 5000...: groups["LF Emulator"]?.append(name)
        case 4000...: groups["HF Emulator"]?.append(name)
        case 3000...: groups["LF Reader"]?.append(name)
        case 2000...: groups["HF Reader"]?.append(name)
        default: groups["Device"]?.append(name)
        }
    }
    return order.compactMap { g -> String? in
        guard let items = groups[g], !items.isEmpty else { return nil }
        return "-- \(g) --\n" + items.joined(separator: "  *  ")
    }.joined(separator: "\n\n")
}

// Device settings are already decoded properly by Settings.swift's
// DeviceSettings/Client.settings() -- no separate text-dump decoder needed
// here; decodeCapabilities above is the genuinely new piece (GET_DEVICE_
// CAPABILITIES / cmd 1035 has no existing binding or decoder at all).
