import Foundation

public struct DeviceSettings: Equatable {
    public static let buttonFunctions = ["None", "Next slot", "Previous slot", "Clone UID", "Battery",
                                         "Field generator", "Standalone disarm", "Standalone toggle",
                                         "Standalone action", "Standalone clear"]
    public var animationMode: UInt8 = 0
    public var buttonA: UInt8 = 0, buttonB: UInt8 = 0, longA: UInt8 = 0, longB: UInt8 = 0
    public var pairing = false
    public var pairingKey = ""
    public var sleepTimeout: UInt8 = 0

    public init() {}
}

@MainActor
public extension Client {
    // GET_DEVICE_SETTINGS returns a fixed 7 + BLE_PAIRING_KEY_LEN (6) = 13-byte prefix
    // (version, animation, 4 button configs, pairing enable, 6-byte pairing key); sleep
    // timeout isn't part of this blob (it moved to its own GET/SET_SLEEP_TIMEOUT command
    // when the on-device settings version was bumped — the firmware's own version byte is
    // informational only here, not a strict-equality gate, so a future bump doesn't break this).
    func settings() async throws -> DeviceSettings {
        let d = [UInt8](try await send(.getDeviceSettings).data)
        guard d.count >= 13 else { throw ClientError.badReply }
        var s = DeviceSettings()
        (s.animationMode, s.buttonA, s.buttonB, s.longA, s.longB) = (d[1], d[2], d[3], d[4], d[5])
        s.pairing = d[6] != 0
        s.pairingKey = String(decoding: d[7..<13], as: UTF8.self)
        s.sleepTimeout = try await sleepTimeout()
        return s
    }

    // Raw bitstream of BE16 command ids the device reports as supported;
    // decodeCapabilities(_:) in Hf14aTrace.swift turns this into readable text.
    func deviceCapabilities() async throws -> Data {
        try await send(.getDeviceCapabilities).data
    }

    func sleepTimeout() async throws -> UInt8 {
        guard let b = try await send(.getSleepTimeout).data.first else { throw ClientError.badReply }
        return b
    }

    // writes only what changed, then saves to flash
    func apply(_ new: DeviceSettings, over old: DeviceSettings) async throws {
        if new.animationMode != old.animationMode { _ = try await send(.setAnimationMode, Data([new.animationMode])) }
        let buttons: [(Cmd, Character, UInt8, UInt8)] = [
            (.setButtonConfig, "A", new.buttonA, old.buttonA),
            (.setButtonConfig, "B", new.buttonB, old.buttonB),
            (.setLongButtonConfig, "A", new.longA, old.longA),
            (.setLongButtonConfig, "B", new.longB, old.longB),
        ]
        for (cmd, button, value, was) in buttons where value != was {
            _ = try await send(cmd, Data([button.asciiValue!, value]))
        }
        if new.pairingKey != old.pairingKey {
            let k = Array(new.pairingKey.utf8)
            guard k.count == 6, k.allSatisfy({ (48...57).contains($0) }) else { throw ClientError.status(0x60) }
            _ = try await send(.setPairingKey, Data(k))
        }
        if new.pairing != old.pairing { _ = try await send(.setPairingEnable, Data([new.pairing ? 1 : 0])) }
        if new.sleepTimeout != old.sleepTimeout { _ = try await send(.setSleepTimeout, Data([new.sleepTimeout])) }
        _ = try await send(.saveSettings)
    }

    func resetSettings() async throws { _ = try await send(.resetSettings) }
    func deleteBonds() async throws { _ = try await send(.deleteBonds) }

    func bleName() async throws -> String {
        String(decoding: try await send(.getBleName).data.prefix { $0 != 0 }, as: UTF8.self)
    }

    func setBleName(_ name: String) async throws {
        guard name.utf8.count <= 20 else { throw ClientError.status(0x60) }
        _ = try await send(.setBleName, Data(name.utf8))
    }

    // 0.1 ppm units, big-endian int16
    func xtalTrim() async throws -> Int16 {
        let d = [UInt8](try await send(.getXtalTrim).data)
        guard d.count >= 2 else { throw ClientError.badReply }
        return Int16(bitPattern: UInt16(d[0]) << 8 | UInt16(d[1]))
    }

    func setXtalTrim(_ v: Int16) async throws {
        _ = try await send(.setXtalTrim, Data(be16(UInt16(bitPattern: v))))
    }

    /// One reading from the live LF-crystal tick counter (LF_XTAL_START/READ/
    /// STOP): `ticks` since the counter was armed, `lapsed` set once the
    /// measurement window has elapsed, `running` while still counting.
    struct XtalReading: Sendable, Equatable { public let ticks: UInt32, lapsed: Bool, running: Bool }

    /// Arms the live tick counter used to measure the LF crystal's actual
    /// frequency (as opposed to xtalTrim()'s stored compensation value) --
    /// read progress with xtalReadTicks(), then xtalStop() to finish.
    func xtalStart() async throws {
        _ = try await send(.lfXtalStart)
    }

    func xtalReadTicks() async throws -> XtalReading {
        try Self.parseXtalReading(try await send(.lfXtalRead).data)
    }

    func xtalStop() async throws -> XtalReading {
        try Self.parseXtalReading(try await send(.lfXtalStop).data)
    }

    private static func parseXtalReading(_ data: Data) throws -> XtalReading {
        let d = [UInt8](data)
        guard d.count >= 6 else { throw ClientError.badReply }
        return XtalReading(ticks: rd32(d[0..<4]), lapsed: d[4] != 0, running: d[5] != 0)
    }
}
