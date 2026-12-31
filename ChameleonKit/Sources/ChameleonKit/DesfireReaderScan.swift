import Foundation

// MARK: - DESFire reader-mode scan (AID enumeration + GetVersion)
//
// Ported from software/script/cli_hf_des.py's _des_wrap/_des_transceive/
// _desfire_get_app_ids/_desfire_select_app/_desfire_get_version -- that file
// is the authoritative reference for the native-ISO DESFire command framing
// (confirmed against real EV1/EV2/EV3 hardware there), so the wrapping and
// field layouts below follow it exactly rather than reconstructing them from
// the Sailfish HfDesPage.qml's own re-implementation.
//
// desfireReaderAuthIso7816 already covers the actual auth handshake (DES/
// 2TDEA/3TDEA/AES) at the firmware level with no per-frame USB round trips --
// this file is the read-only "what's on this card" companion to that: no
// crypto, just application enumeration and version/UID identification, both
// usable before you even have a key.

public struct DesfireVersionInfo: Sendable {
    public var hwVendor, hwType, hwSubtype, hwMajor, hwMinor, hwStorage, hwProto: UInt8?
    public var swVendor, swType, swSubtype, swMajor, swMinor, swStorage, swProto: UInt8?
    public var uid: Data?
    public var batch: Data?
    public var prodWeek, prodYear: UInt8?
    /// Raw HW/SW/production frames (SW1/SW2 stripped), for diagnosis/display
    /// when a frame is shorter than expected.
    public var rawFrames: [Data] = []

    public var vendorName: String { hwVendor.flatMap { DesfireReaderScan.vendorNames[$0] } ?? "unknown" }
    public var typeName: String { hwType.flatMap { DesfireReaderScan.hwTypeNames[$0] } ?? "unknown" }
    /// EV generation, keyed on hw_major exactly like PM3: hw_subtype is
    /// always 0x01 across EV1/EV2/EV3 and can't distinguish them.
    public var generationName: String { hwMajor.flatMap { DesfireReaderScan.hwMajorNames[$0] } ?? "unknown" }
    public var storageName: String { hwStorage.flatMap { DesfireReaderScan.storageNames[$0] } ?? "unknown" }
    public var protocolName: String { hwProto.flatMap { DesfireReaderScan.protocolNames[$0] } ?? "unknown" }
}

public enum DesfireReaderScanError: LocalizedError {
    case noResponse(UInt8), unexpectedSw(UInt8, UInt8), empty(UInt8)
    public var errorDescription: String? {
        switch self {
        case .noResponse(let c): return "No response to DESFire command 0x\(String(c, radix: 16))"
        case .unexpectedSw(let s1, let s2): return "Unexpected SW1=0x\(String(s1, radix: 16)) SW2=0x\(String(s2, radix: 16))"
        case .empty(let c): return "Empty response to DESFire command 0x\(String(c, radix: 16))"
        }
    }
}

public enum DesfireReaderScan {
    static let vendorNames: [UInt8: String] = [0x04: "NXP"]
    static let hwTypeNames: [UInt8: String] = [0x01: "DESFire", 0x81: "DESFire (SW)"]
    static let hwMajorNames: [UInt8: String] = [
        0x00: "MF3ICD40 (D40)", 0x01: "EV1", 0x12: "EV2", 0x30: "Light", 0x33: "EV3",
    ]
    static let storageNames: [UInt8: String] = [0x16: "2 KB", 0x18: "4 KB", 0x1A: "8 KB"]
    static let protocolNames: [UInt8: String] = [
        0x03: "ISO 14443-3", 0x04: "ISO 14443-4", 0x05: "ISO 14443-3, 14443-4",
    ]

    /// ISO 7816-4 "native ISO" envelope: CLA=90 INS=cmd P1=00 P2=00 [Lc data] Le=00.
    static func wrap(_ cmd: UInt8, _ data: Data = Data()) -> Data {
        if data.isEmpty { return Data([0x90, cmd, 0x00, 0x00, 0x00]) }
        return Data([0x90, cmd, 0x00, 0x00, UInt8(data.count)]) + data + Data([0x00])
    }
}

extension Client {
    /// Selects the card (with RATS) and sends one ISO14443-4 T=CL APDU in a
    /// single firmware call, avoiding the USB/BLE round-trip gap that would
    /// depower the card -- matches chameleon_cmd.py's hf14a_4_reader_apdu
    /// exactly (raw APDU in, raw response bytes out, no PCB/CRC).
    public func hf14a4ReaderApdu(_ apdu: Data) async throws -> Data {
        try await send(.hf14a4ReaderApdu, apdu, timeout: 3, ok: [Status.success, Status.hfOK]).data
    }

    /// One native DESFire command via the ISO-wrapped APDU, matching
    /// _des_transceive: strips the trailing 91/SW2, returns (payload, SW2)
    /// where SW2 0x00=OK, 0xAF=more frames, anything else=error.
    private func desTransceive(_ cmd: UInt8, _ data: Data = Data()) async throws -> (payload: Data, status: UInt8) {
        let rdata = try await hf14a4ReaderApdu(DesfireReaderScan.wrap(cmd, data))
        guard rdata.count >= 2 else { throw DesfireReaderScanError.empty(cmd) }
        let sw1 = rdata[rdata.count - 2], sw2 = rdata[rdata.count - 1]
        guard sw1 == 0x91 else { throw DesfireReaderScanError.unexpectedSw(sw1, sw2) }
        return (rdata.prefix(rdata.count - 2), sw2)
    }

    /// GetApplicationIDs (0x6A) + continuation frames (0xAF) -- every AID the
    /// card has, as 3-byte values in wire order.
    public func desfireGetAppIds() async throws -> [Data] {
        var aids: [Data] = []
        var (payload, status) = try await desTransceive(0x6A)
        func collect(_ p: Data) { var i = 0; while i + 3 <= p.count { aids.append(p.subdata(in: (p.startIndex + i)..<(p.startIndex + i + 3))); i += 3 } }
        collect(payload)
        while status == 0xAF {
            (payload, status) = try await desTransceive(0xAF)
            collect(payload)
        }
        return aids
    }

    /// SelectApplication (0x5A) for a 3-byte AID (PICC level if nil).
    public func desfireSelectApp(_ aid: Data) async throws -> Bool {
        guard aid.count == 3 else { throw ClientError.badReply }
        let (_, status) = try await desTransceive(0x5A, aid)
        return status == 0x00
    }

    /// GetVersion (0x60/0xAF/0xAF): HW frame, SW frame, UID/batch/production
    /// frame. Each call re-selects the card (no multi-frame firmware command
    /// for this exists yet, unlike desfireReaderGetVersion's single-session
    /// path for the EMULATED card), so a real card may only return the HW
    /// frame if it drops the field between calls -- every field is filled in
    /// independently so a short response still yields partial info.
    public func desfireGetVersion() async throws -> DesfireVersionInfo {
        var info = DesfireVersionInfo()
        var (hw, status) = try await desTransceive(0x60)
        info.rawFrames.append(hw)
        let hwBytes = [UInt8](hw)
        if hwBytes.count >= 1 { info.hwVendor = hwBytes[0] }
        if hwBytes.count >= 2 { info.hwType = hwBytes[1] }
        if hwBytes.count >= 3 { info.hwSubtype = hwBytes[2] }
        if hwBytes.count >= 4 { info.hwMajor = hwBytes[3] }
        if hwBytes.count >= 5 { info.hwMinor = hwBytes[4] }
        if hwBytes.count >= 6 { info.hwStorage = hwBytes[5] }
        if hwBytes.count >= 7 { info.hwProto = hwBytes[6] }
        if status == 0xAF {
            let (sw, st2) = try await desTransceive(0xAF)
            status = st2
            info.rawFrames.append(sw)
            let swBytes = [UInt8](sw)
            if swBytes.count >= 1 { info.swVendor = swBytes[0] }
            if swBytes.count >= 2 { info.swType = swBytes[1] }
            if swBytes.count >= 3 { info.swSubtype = swBytes[2] }
            if swBytes.count >= 4 { info.swMajor = swBytes[3] }
            if swBytes.count >= 5 { info.swMinor = swBytes[4] }
            if swBytes.count >= 6 { info.swStorage = swBytes[5] }
            if swBytes.count >= 7 { info.swProto = swBytes[6] }
        }
        if status == 0xAF {
            let (p3, _) = try await desTransceive(0xAF)
            info.rawFrames.append(p3)
            if p3.count >= 7 { info.uid = p3.prefix(7) }
            if p3.count >= 12 { info.batch = p3.subdata(in: (p3.startIndex + 7)..<(p3.startIndex + 12)) }
            if p3.count >= 13 { info.prodWeek = p3[p3.startIndex + 12] }
            if p3.count >= 14 { info.prodYear = p3[p3.startIndex + 13] }
        }
        // Fallback: derive SW generation from HW when the SW frame is missing
        // or the field stack doesn't relay it -- matches _desfire_get_version's
        // _DESFIRE_HW_MAJOR_TO_SW_MAJOR table exactly.
        if info.swMajor == nil, let hwMajor = info.hwMajor {
            let table: [UInt8: UInt8] = [0x01: 1, 0x12: 2, 0x30: 3, 0x33: 3]
            info.swMajor = table[hwMajor] ?? hwMajor
            info.swMinor = 0
        }
        if info.swStorage == nil { info.swStorage = info.hwStorage }
        if info.swProto == nil { info.swProto = info.hwProto }
        return info
    }
}
