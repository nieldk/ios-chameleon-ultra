import Foundation

// values from chameleon_enum.py
public enum Cmd: UInt16 {
    case getAppVersion = 1000, changeDeviceMode = 1001, getDeviceMode = 1002
    case setActiveSlot = 1003, setSlotTagType = 1004, setSlotDataDefault = 1005
    case setSlotEnable = 1006, setSlotTagNick = 1007, slotDataConfigSave = 1009
    case getDeviceChipID = 1011, getGitVersion = 1017, getActiveSlot = 1018
    case getSlotInfo = 1019, getEnabledSlots = 1023, getBatteryInfo = 1025
    case getDeviceModel = 1033, getAllSlotNicks = 1038
    case hf14aScan = 2000
    case em410xScan = 3000, hidProxScan = 3002, vikingScan = 3004
    case em410xSetEmuID = 5000, em410xGetEmuID = 5001
}

public enum Status {
    public static let hfOK: UInt16 = 0x00
    public static let hfNoTag: UInt16 = 0x01
    public static let lfOK: UInt16 = 0x40
    public static let lfNoTag: UInt16 = 0x41
    public static let success: UInt16 = 0x68

    public static func text(_ s: UInt16) -> String {
        switch s {
        case 0x01: return "HF tag not found"
        case 0x06: return "HF tag auth fail"
        case 0x41: return "LF tag not found"
        case 0x60: return "Parameter error"
        case 0x66: return "Device mode error"
        case 0x67: return "Invalid command"
        case 0x69: return "Not implemented"
        case 0x70: return "Flash write failed"
        case 0x71: return "Flash read failed"
        case 0x72: return "Invalid card type in slot"
        default: return String(format: "Status 0x%02X", s)
        }
    }
}

public enum Sense: UInt8 { case lf = 1, hf = 2 }

public enum TagType {
    public static let names: [UInt16: String] = [
        100: "EM410X", 101: "EM410X/16", 102: "EM410X/32", 103: "EM410X/64",
        104: "EM410X Electra", 105: "FDX-B", 150: "PAC/Stanley", 170: "Viking",
        180: "Jablotron", 200: "HIDProx", 201: "ioProx", 202: "Pyramid", 203: "Paradox",
        310: "IDTECK", 311: "Indala", 400: "Hitag2",
        1000: "MIFARE Mini", 1001: "MIFARE Classic 1K", 1002: "MIFARE Classic 2K",
        1003: "MIFARE Classic 4K", 1004: "MIFARE Plus 2K SL1", 1005: "MIFARE Plus 4K SL1",
        1006: "MIFARE Plus 2K SL3", 1007: "MIFARE Plus 4K SL3",
        1100: "NTAG 213", 1101: "NTAG 215", 1102: "NTAG 216", 1103: "Ultralight",
        1104: "Ultralight C", 1105: "UL EV1 640b", 1106: "UL EV1 1312b",
        1107: "NTAG 210", 1108: "NTAG 212",
        1300: "DESFire EV1 2K", 1301: "DESFire EV1 4K", 1302: "DESFire EV1 8K",
        1303: "DESFire EV2 2K", 1304: "DESFire EV2 4K", 1305: "DESFire EV2 8K",
        1306: "DESFire EV3 2K", 1307: "DESFire EV3 4K", 1308: "DESFire EV3 8K",
        2000: "ST25TA", 3000: "ISO14443-4 T=CL", 3001: "SEOS", 4000: "ST25TB512-AT",
    ]

    public static func name(_ t: UInt16) -> String {
        t == 0 ? "Empty" : names[t] ?? "Type \(t)"
    }

    public static var lf: [UInt16] { names.keys.filter { $0 < 999 }.sorted() }
    public static var hf: [UInt16] { names.keys.filter { $0 >= 1000 }.sorted() }
}
