import Foundation

// MARK: - Debug log / bootloader diagnostics / flash records
//
// Phreakbyte-only diagnostics (DATA_CMD_LOG_*, BL_INFO, FDS_*) for inspecting
// a device without SWD: the persistent flash-backed debug log, read-only
// bootloader-forwarding state, and a generic FDS flash-record dump. Confirmed
// against current upstream firmware/application/src/app_cmd.c.

public struct LogStatus: Equatable {
    public let level: UInt8          // 0 off .. 4 debug
    public let failed: Bool
    public let pages: UInt8
    public let stored, pending, dropped, boots, err: UInt32
}

public struct FdsRecord: Equatable, Identifiable {
    public let fileId, key, lengthBytes: UInt16
    public var id: String { "\(fileId)-\(key)" }
}

extension Client {
    public func logGetStatus() async throws -> LogStatus {
        // PACKED { level u8, failed u8, pages u8, reserved u8, stored/pending/
        // dropped/boots/err each u32 BE } = 4 + 5*4 = 24 bytes.
        let d = [UInt8](try await send(.logGetStatus, Data(), timeout: 2).data)
        guard d.count >= 24 else { throw ClientError.badReply }
        func u32(_ o: Int) -> UInt32 { (UInt32(d[o]) << 24) | (UInt32(d[o+1]) << 16) | (UInt32(d[o+2]) << 8) | UInt32(d[o+3]) }
        return LogStatus(level: d[0], failed: d[1] != 0, pages: d[2],
                          stored: u32(4), pending: u32(8), dropped: u32(12), boots: u32(16), err: u32(20))
    }

    public func logSetLevel(_ level: UInt8) async throws {
        _ = try await send(.logSetLevel, Data([level]))
    }

    public func logClear() async throws {
        _ = try await send(.logClear)
    }

    /// Reads the whole persistent log as text, 512 bytes at a time (matching
    /// the firmware's DATA_CMD_LOG_READ cap), stopping on a short/empty read.
    public func logReadAll(progress: ((Int) -> Void)? = nil) async throws -> String {
        var offset: UInt32 = 0
        var out = Data()
        while true {
            let payload = be32(offset) + be16(512)
            let r = try await send(.logRead, Data(payload), timeout: 3)
            if r.data.isEmpty { break }
            out += r.data
            offset += UInt32(r.data.count)
            progress?(out.count)
            if r.data.count < 512 { break }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Raw BL_INFO payload: 31 little-endian u32 words (NRFFW/MBR/REGOUT0/
    /// SP+reset@0xF3000/8 ACL regions), a 64-byte bootloader info block, then
    /// a 4-byte CRC32 of the bootloader region — all opaque to the client,
    /// returned as-is for display/debugging rather than fully decoded.
    public func blInfo() async throws -> Data {
        try await send(.blInfo, Data(), timeout: 3).data
    }

    public func fdsList() async throws -> [FdsRecord] {
        let d = [UInt8](try await send(.fdsList, Data(), timeout: 3).data)
        var out: [FdsRecord] = []
        var i = 0
        while i + 6 <= d.count {
            out.append(FdsRecord(fileId: (UInt16(d[i]) << 8) | UInt16(d[i+1]),
                                  key: (UInt16(d[i+2]) << 8) | UInt16(d[i+3]),
                                  lengthBytes: (UInt16(d[i+4]) << 8) | UInt16(d[i+5])))
            i += 6
        }
        return out
    }

    /// Reads a flash record (by file_id/key) in chunks, from `offset` for `length`
    /// bytes (0 = as much as fits a frame). Protected records (U2F key material)
    /// read back STATUS_FLASH_READ_FAIL, same as a nonexistent record.
    public func fdsRead(fileId: UInt16, key: UInt16, offset: UInt16 = 0, length: UInt16 = 0) async throws -> Data {
        let payload = [UInt8(fileId >> 8), UInt8(fileId & 0xFF), UInt8(key >> 8), UInt8(key & 0xFF),
                       UInt8(offset >> 8), UInt8(offset & 0xFF), UInt8(length >> 8), UInt8(length & 0xFF)]
        return try await send(.fdsRead, Data(payload), timeout: 3).data
    }

    /// Reads a whole FDS record across as many fdsRead() calls as needed.
    public func fdsReadAll(_ rec: FdsRecord) async throws -> Data {
        var out = Data()
        while out.count < rec.lengthBytes {
            let chunk = try await fdsRead(fileId: rec.fileId, key: rec.key, offset: UInt16(out.count))
            if chunk.isEmpty { break }
            out += chunk
        }
        return out
    }

    public func getDfuSettingsVersion() async throws -> (app: UInt32, bootloader: UInt32) {
        let d = [UInt8](try await send(.getDfuSettingsVersion, Data(), timeout: 2).data)
        guard d.count == 8 else { throw ClientError.badReply }
        func u32(_ o: Int) -> UInt32 { (UInt32(d[o]) << 24) | (UInt32(d[o+1]) << 16) | (UInt32(d[o+2]) << 8) | UInt32(d[o+3]) }
        return (u32(0), u32(4))
    }
}
