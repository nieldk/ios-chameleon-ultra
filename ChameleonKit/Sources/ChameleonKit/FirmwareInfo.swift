import Foundation

extension Client {
    /// Reboots into the Nordic Secure DFU bootloader; the device replies to
    /// nothing after this (send_cmd_auto(..., close=True) upstream) and the
    /// BLE link drops within a few hundred ms as it resets.
    public func enterBootloader() {
        sendNoReply(.enterBootloader)
    }

    /// Reboots into the standalone UF2 mass-storage flasher (Phreakbyte-only
    /// `hw flasher` mode); the CLI port disappears and a drive appears.
    public func enterFlasher() async throws {
        _ = try await send(.enterFlasher, Data(), timeout: 15, ok: [Status.success])
    }

    public func getBootloaderVersion() async throws -> UInt32? {
        let r = try await send(.getBootloaderVersion, Data(), ok: [Status.success])
        if r.data.count == 4 {
            return (UInt32(r.data[0]) << 24) | (UInt32(r.data[1]) << 16) | (UInt32(r.data[2]) << 8) | UInt32(r.data[3])
        } else if r.data.count == 2 {
            return (UInt32(r.data[0]) << 8) | UInt32(r.data[1])
        }
        return nil
    }

    public func getDfuAppVersion() async throws -> UInt32 {
        let r = try await send(.getDfuAppVersion, Data(), ok: [Status.success])
        guard r.data.count == 4 else { throw ClientError.badReply }
        return (UInt32(r.data[0]) << 24) | (UInt32(r.data[1]) << 16) | (UInt32(r.data[2]) << 8) | UInt32(r.data[3])
    }
}
