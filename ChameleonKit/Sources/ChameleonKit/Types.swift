import Foundation

// values from chameleon_enum.py
public enum Cmd: UInt16, CaseIterable {
    case getAppVersion = 1000, changeDeviceMode = 1001, getDeviceMode = 1002
    case setActiveSlot = 1003, setSlotTagType = 1004, setSlotDataDefault = 1005
    case setSlotEnable = 1006, setSlotTagNick = 1007, slotDataConfigSave = 1009
    case getDeviceChipID = 1011, getGitVersion = 1017, getActiveSlot = 1018
    case getSlotInfo = 1019, getEnabledSlots = 1023, getBatteryInfo = 1025
    case getDeviceModel = 1033, getDeviceCapabilities = 1035, getAllSlotNicks = 1038
    case hf14aScan = 2000, hf14aEnum = 2028
    case em410xScan = 3000, hidProxScan = 3002, vikingScan = 3004
    case em410xSetEmuID = 5000, em410xGetEmuID = 5001

    // LF
    case em410xWrite = 3001, hidProxWrite = 3003, vikingWrite = 3005, electraWrite = 3006
    case ioProxScan = 3010, ioProxWrite = 3011, ioProxDecodeRaw = 3012, ioProxCompose = 3013, pacScan = 3014, pacWrite = 3015
    case adcGenericRead = 3009
    case hf14aLockUid = 2031
    case lfXtalStart = 3042, lfXtalRead = 3043, lfXtalStop = 3044
    case t55Write = 3016, t55Read = 3017, idteckWrite = 3018, jablotronScan = 3019, jablotronWrite = 3020
    case pyramidScan = 3021, paradoxScan = 3022, paradoxWrite = 3023, fdxbScan = 3024, fdxbWrite = 3025
    case indalaScan = 3026, indalaWrite = 3027, em4x05Scan = 3030, lfSearch = 3033
    case hitag2Read = 3034, hitag2CryptoRead = 3045, hitag2Raw = 3046, hitag2Crack = 3047, hitag2GenNonces = 3048
    case hidProxSetEmuID = 5002, hidProxGetEmuID = 5003, vikingSetEmuID = 5004, vikingGetEmuID = 5005
    case pacSetEmuID = 5006, pacGetEmuID = 5007, ioProxSetEmuID = 5008, ioProxGetEmuID = 5009
    case jablotronSetEmuID = 5010, jablotronGetEmuID = 5011, idteckSetEmuID = 5012, idteckGetEmuID = 5013
    case paradoxSetEmuID = 5014, paradoxGetEmuID = 5015, indalaSetEmuID = 5016, indalaGetEmuID = 5017
    case hitag2SetEmu = 5018, hitag2GetEmu = 5019, hitag2GetNonces = 5020, hitag2ClearNonces = 5021
    case fdxbSetEmuID = 5022, fdxbGetEmuID = 5023

    // settings
    case saveSettings = 1013, resetSettings = 1014, setAnimationMode = 1015
    case setButtonConfig = 1027, setLongButtonConfig = 1029, setPairingKey = 1030, deleteBonds = 1032
    case getDeviceSettings = 1034, setPairingEnable = 1037
    case getSleepTimeout = 1039, setSleepTimeout = 1040
    case getBleName = 1063, getXtalTrim = 1064, setXtalTrim = 1065, setBleName = 1068

    // emulator memory
    case mf1WriteBlock = 4000, setAntiColl = 4001, mf1SetDetection = 4004, mf1DetectionCount = 4005
    case mf1DetectionLog = 4006, mf1ReadBlock = 4008, mf1GetConfig = 4009, mf1SetGen1a = 4011
    case mf1SetGen2 = 4013, mf1SetBlockAntiColl = 4015, mf1SetWriteMode = 4017, getAntiColl = 4018
    case mfuSetUidMagic = 4020, mfuReadPage = 4021, mfuWritePage = 4022, mfuGetVersion = 4023
    case mfuSetVersion = 4024, mfuGetSignature = 4025, mfuSetSignature = 4026, mfuGetCounter = 4027
    case mfuSetCounter = 4028, mfuResetAuth = 4029, mfuPageCount = 4030, mfuSetWriteMode = 4032
    case mfuSetDetection = 4033, mfuDetectionCount = 4034, mfuDetectionLog = 4035, mfuGetConfig = 4037
    case mf1SetFieldOffReset = 4038, mf1GetFieldOffReset = 4039, mf1GetPrng = 4040, mf1SetPrng = 4041
    case mf1DetectSupport = 2001, mf1DetectPrng = 2002, mf1StaticNestedAcquire = 2003
    case mf1DarksideAcquire = 2004, mf1DetectNtDist = 2005, mf1NestedAcquire = 2006
    case mf1AuthOneKeyBlock = 2007, mf1ReadOneBlock = 2008, mf1WriteOneBlock = 2009
    case hf14aRaw = 2010, mf1ManipulateValueBlock = 2011, mf1CheckKeysOfSectors = 2012
    case mf1HardNestedAcquire = 2013, mf1CheckKeysOnBlock = 2015
    case hf14aAuthTrace = 2017
    case mf0UlcAuth = 2018, mf0UlcRead = 2019, hf14aSniff = 2020, mf0UlcWrite = 2021, mf0UlcSetKey = 2022
    case hf14bScan = 2024, lfSniff = 3031
    case st25tbScan = 2025, hf14bCtsDump = 2026, hf14b4ReaderApdu = 2027
    case hf14b4EmrtdBac = 2029, hf14b4EmrtdPace = 2030, hf14b4EmrtdSm = 2032
    case st25taGetInfo = 4055, st25taReadNdef = 4056, st25taWriteNdef = 4047, st25taSetConfig = 4048
    case hf14aPassiveRecv = 2023
    case mfplusGetInfo = 4049, mfplusWritePerso = 4050, mf1MagicAuth = 4051, mfplusCommitPerso = 4052
    case st25tbSetEmuData = 4053, st25tbGetEmuData = 4054
    case desfireSetCredential = 6006, desfireGetCredential = 6007, desfireGetInfo = 6008
    case desfireFactoryBlank = 6009, desfireGetStats = 6011
    case desfireReaderAuthIso7816 = 6012, desfireReaderGetVersion = 6013
    case standaloneGetMode = 7000, standaloneSetMode = 7001, standaloneGetConfig = 7002
    case standaloneSetConfig = 7003, standaloneGetResult = 7004, standaloneClearResult = 7005
    case standaloneTrigger = 7006, standaloneGetSizes = 7007, standaloneRelayDiag = 7008
    case standaloneDisarm = 7009, standaloneGetAvailable = 7011, standaloneGetResultFor = 7012
    case standaloneClearResultFor = 7013, standaloneGetStatus = 7014, standaloneEsbInjectLoad = 7015
    case enterBootloader = 1010, enterFlasher = 1067, wipeFds = 1020, bleBench = 1066
    case getFreeMemory = 1062
    case hf14aGetConfig = 2200, hf14aSetConfig = 2201
    case getBootloaderVersion = 1061, getDfuAppVersion = 1046
    case getDfuSettingsVersion = 1054, setDfuSettingsVersion = 1055
    case hf14a4ApduRecv = 6000, hf14a4ApduSend = 6001, hf14a4SetAntiColl = 6002
    case hf14a4StaticResp = 6003, hf14a4ReaderApdu = 6004, hf14a4EmvScan = 6005
    case hf14a4StaticRespInfo = 6014, hf14a4StaticRespDump = 6015

    // debug log / bootloader diagnostics / flash records (Phreakbyte-only)
    case logGetStatus = 1047, logSetLevel = 1048, logRead = 1049, logClear = 1050
    case blInfo = 1057, fdsList = 1058, fdsRead = 1059

    // logic analyser (Phreakbyte-only)
    case logicArm = 3037, logicRead = 3038, logicStop = 3039, logicSpiRead = 3040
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
