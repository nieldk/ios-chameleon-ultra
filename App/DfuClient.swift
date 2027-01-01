import Foundation
import CoreBluetooth
import ZIPFoundation

/// Nordic Secure DFU client (nRF52 bootloader), for flashing a new application
/// image once the device has rebooted into DFU mode via Client.enterBootloader().
/// Protocol: Secure DFU Service 0xFE59, Control Point + Packet characteristics,
/// object types Command(1)/Data(2), opcodes Create/SetPRN/Checksum/Execute/Select.
@MainActor
final class DfuClient: NSObject, ObservableObject {
    @Published var status = "Idle"
    @Published var progress: Double = 0

    private let dfuServiceUUID = CBUUID(string: "FE59")
    private let controlPointUUID = CBUUID(string: "8EC90001-F315-4F60-9FB8-838830DAEA50")
    private let packetUUID = CBUUID(string: "8EC90002-F315-4F60-9FB8-838830DAEA50")

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var controlPoint: CBCharacteristic?
    private var packetChar: CBCharacteristic?

    private var readyContinuation: CheckedContinuation<Void, Never>?
    private var scanContinuation: CheckedContinuation<CBPeripheral, Error>?
    private var connectContinuation: CheckedContinuation<Void, Error>?
    private var serviceContinuation: CheckedContinuation<Void, Error>?
    private var notifyContinuation: CheckedContinuation<Data, Error>?
    private var pendingChunks: [Data] = []
    private var writeReadyContinuation: CheckedContinuation<Void, Never>?
    // Packet-characteristic write size. Negotiated once from the connection's
    // MTU, then shrunk to 20 bytes as a last resort if an object keeps failing
    // its checksum -- matches Sailfish's NordicDfuBle m_pktChunk fallback.
    private var pktMtu: Int = 20
    // Set once run() has thrown or returned. A disconnect that arrives after
    // that point is the device rebooting out of DFU mode -- expected whether
    // the update succeeded or the bootloader just rejected the image -- not
    // new information, so it must not stomp a more specific status (e.g. a
    // rejection's result code) that was already surfaced.
    private var finished = false

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
    }

    enum DfuError: LocalizedError {
        case badPackage, noMatch, writeFailed, badResponse(UInt8, UInt8?), noPeripheral, disconnected(Error?)

        // Matches nrf_dfu_req_handler.h's nrf_dfu_result_t (the Control Point's
        // primary result byte).
        private static func resultName(_ r: UInt8) -> String {
            switch r {
            case 0x00: return "invalid opcode"
            case 0x02: return "opcode not supported"
            case 0x03: return "missing or invalid parameter"
            case 0x04: return "not enough memory for the data object"
            case 0x05: return "data object does not match the firmware/hardware requirements, or the signature is wrong"
            case 0x07: return "not a valid object type"
            case 0x08: return "operation not permitted in the current DFU state"
            case 0x0A: return "operation failed"
            case 0x0B: return "extended error"
            default: return "result code \(r)"
            }
        }

        // Matches nrf_dfu_handling_error.h's nrf_dfu_ext_error_code_t -- the
        // byte that follows a primary result of 0x0B (EXT_ERROR), with the
        // actual reason.
        private static func extendedName(_ e: UInt8) -> String {
            switch e {
            case 0x00: return "no extended error code was set (bootloader-side bug)"
            case 0x01: return "invalid error code"
            case 0x02: return "command format was incorrect"
            case 0x03: return "command not supported or unknown"
            case 0x04: return "init command invalid (incorrect format, or missing fields for the current policy)"
            case 0x05: return "firmware version too low (must be greater than the version already installed)"
            case 0x06: return "hardware version of the device doesn't match what the update requires"
            case 0x07: return "none of the update's supported SoftDevices match the one installed"
            case 0x08: return "init packet has no signature"
            case 0x09: return "hash type in the init packet isn't supported"
            case 0x0A: return "couldn't calculate the firmware image's hash"
            case 0x0B: return "signature type is unknown or unsupported"
            case 0x0C: return "received firmware's hash doesn't match the init packet's hash (signature/CRC mismatch)"
            case 0x0D: return "not enough flash space for the firmware"
            default: return "extended error code \(e)"
            }
        }

        var errorDescription: String? {
            switch self {
            case .badPackage: return "Not a valid DFU package (missing manifest.json)"
            case .noMatch: return "No device advertising the DFU service was found"
            case .writeFailed: return "BLE write failed"
            case .badResponse(let r, let ext):
                if r == 0x0B, let ext {
                    return "Device rejected the step: \(Self.extendedName(ext))"
                }
                return "Device rejected the step: \(Self.resultName(r))"
            case .noPeripheral: return "Not connected"
            case .disconnected(let e):
                return "Bootloader disconnected mid-transfer"
                    + (e.map { " (\($0.localizedDescription))" } ?? "") + " -- try flashing again."
            }
        }
    }

    // MARK: - Package parsing (nrfutil-style DFU .zip: manifest.json + .dat + .bin)

    private struct Manifest: Decodable {
        struct Image: Decodable { let dat_file: String; let bin_file: String }
        struct ManifestInner: Decodable { let application: Image? }
        let manifest: ManifestInner
    }

    private func loadPackage(_ zipURL: URL) throws -> (initPacket: Data, firmware: Data) {
        let archive = try Archive(url: zipURL, accessMode: .read)
        guard let manifestEntry = archive["manifest.json"] else { throw DfuError.badPackage }
        var manifestData = Data()
        _ = try archive.extract(manifestEntry) { manifestData.append($0) }
        let manifest = try JSONDecoder().decode(Manifest.self, from: manifestData)
        guard let app = manifest.manifest.application,
              let datEntry = archive[app.dat_file], let binEntry = archive[app.bin_file] else {
            throw DfuError.badPackage
        }
        var dat = Data(), bin = Data()
        _ = try archive.extract(datEntry) { dat.append($0) }
        _ = try archive.extract(binEntry) { bin.append($0) }
        return (dat, bin)
    }

    // MARK: - Top-level flow

    private func waitUntilReady() async {
        if central.state == .poweredOn { return }
        await withCheckedContinuation { c in readyContinuation = c }
    }

    func run(packageURL: URL) async throws {
        finished = false
        defer { finished = true }
        status = "Reading DFU package…"
        let (initPacket, firmware) = try loadPackage(packageURL)

        await waitUntilReady()
        status = "Scanning for bootloader…"
        let p = try await withCheckedThrowingContinuation { (c: CheckedContinuation<CBPeripheral, Error>) in
            scanContinuation = c
            central.scanForPeripherals(withServices: [dfuServiceUUID])
            Task {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if let c = self.scanContinuation { self.scanContinuation = nil; c.resume(throwing: DfuError.noMatch) }
            }
        }
        peripheral = p
        p.delegate = self

        status = "Connecting…"
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connectContinuation = c
            central.connect(p)
        }

        status = "Discovering DFU service…"
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            serviceContinuation = c
            p.discoverServices([dfuServiceUUID])
        }

        guard let cp = controlPoint, let pk = packetChar else { throw DfuError.noPeripheral }
        pktMtu = min(max(Int(peripheral?.maximumWriteValueLength(for: .withoutResponse) ?? 20), 20), 244)

        // Disable Packet Receipt Notification (nrfutil/Sailfish both do this
        // explicitly rather than relying on the bootloader's own default).
        writeCP([0x02, 0x00, 0x00])
        _ = try await awaitResponse()

        status = "Sending init packet…"
        try await sendObject(type: 0x01, data: initPacket, cp: cp, pk: pk)

        status = "Sending firmware…"
        try await sendFirmware(firmware, cp: cp, pk: pk)

        status = "Done — device is rebooting into the new firmware."
        progress = 1
    }

    // MARK: - Secure DFU protocol

    private func writeCP(_ bytes: [UInt8]) {
        guard let p = peripheral, let cp = controlPoint else { return }
        p.writeValue(Data(bytes), for: cp, type: .withResponse)
    }

    private func writePackets(_ packets: [Data], pk: CBCharacteristic) async {
        pendingChunks = packets
        guard let p = peripheral else { return }
        while !pendingChunks.isEmpty {
            if p.canSendWriteWithoutResponse {
                p.writeValue(pendingChunks.removeFirst(), for: pk, type: .withoutResponse)
                // The CLI (chameleon_dfu.py's BleTransport) paces every write-without-
                // response with a 5ms sleep -- canSendWriteWithoutResponse only reflects
                // CoreBluetooth's local queue, not whether the bootloader's SoftDevice has
                // actually drained the previous packet over the air. Writing flat-out can
                // outrun that and drop the link entirely (a raw disconnect, not a checksum
                // error) within the first second or two of the data phase.
                try? await Task.sleep(nanoseconds: 5_000_000)
            } else {
                await withCheckedContinuation { c in writeReadyContinuation = c }
            }
        }
    }

    private func awaitResponse() async throws -> [UInt8] {
        let data = try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
            notifyContinuation = c
        }
        let b = [UInt8](data)
        guard b.count >= 3, b[0] == 0x60 else { throw DfuError.badResponse(0xFF, nil) }
        guard b[2] == 0x01 else {
            // Primary result 0x0B (EXT_ERROR) carries one more byte with the
            // actual reason (nrf_dfu_handling_error.h) -- without it every
            // rejection just reads "result code 11" regardless of cause.
            let ext: UInt8? = (b[2] == 0x0B && b.count >= 4) ? b[3] : nil
            throw DfuError.badResponse(b[2], ext)
        }
        return b
    }

    /// type: 0x01 = command (init packet), 0x02 = data (firmware chunk-object)
    ///
    /// CALC_CHECKSUM's offset/CRC are cumulative over every object sent so far
    /// in *this* call -- not reset per object -- confirmed against both
    /// reference clients: the CLI's SecureDFU._stream() threads `crc` through
    /// `zlib.crc32(part, crc)` across the whole `offsets` loop inside one
    /// flash_object() call, and Sailfish's transferObject() does the same via
    /// its `running` accumulator, only resetting between the init-packet and
    /// firmware phases (each its own sendObject()/flash_object() call). The
    /// previous version recomputed crc32(chunk) fresh per object, which only
    /// happened to match on a single-object transfer (the init packet, almost
    /// always under one max_size chunk) and mismatched from the second
    /// firmware object onward -- every multi-object firmware image, every time.
    private func sendObject(type: UInt8, data: Data, cp: CBCharacteristic, pk: CBCharacteristic) async throws {
        // Select, to learn the object's max size (how the bootloader wants it chunked)
        writeCP([0x06, type])
        let sel = try await awaitResponse()
        let maxSize = sel.count >= 7 ? UInt32(sel[3]) | (UInt32(sel[4]) << 8) | (UInt32(sel[5]) << 16) | (UInt32(sel[6]) << 24) : UInt32(data.count)
        var sent = 0
        var crc: UInt32 = 0
        while sent < data.count {
            let n = min(Int(maxSize), data.count - sent)
            let chunk = data.subdata(in: sent..<(sent + n))
            crc = try await sendOneObject(type: type, chunk: chunk, baseOffset: sent, baseCrc: crc, cp: cp, pk: pk)
            sent += n
            if type == 0x02 { progress = min(0.99, Double(sent) / Double(max(data.count, 1))) }
        }
    }

    // After a CRC failure, let the bootloader settle before resending the
    // object: an immediate resend can be answered with INVALID_OBJECT over
    // BLE (a known bootloader quirk, not specific to this fork --
    // taichunmin/chameleon-ultra.js#298). Matches Sailfish's NordicDfuBle and
    // the CLI's SecureDFU, which both retry (3 and 10 times respectively);
    // Sailfish also shrinks to 20-byte packets as a last resort. Without
    // this, a single dropped packet or CRC mismatch anywhere in the transfer
    // aborted the whole flash.
    private static let resendDelayNanos: UInt64 = 300_000_000

    private func sendOneObject(type: UInt8, chunk: Data, baseOffset: Int, baseCrc: UInt32,
                                cp: CBCharacteristic, pk: CBCharacteristic) async throws -> UInt32 {
        var lastError: Error = DfuError.writeFailed
        for attempt in 0..<3 {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: Self.resendDelayNanos)
                if attempt >= 2, pktMtu > 20 {
                    pktMtu = 20
                    status = "Resend — dropping to 20-byte packets"
                }
                // Resync, matching the CLI: re-SELECT before retrying so the
                // bootloader's reported offset/CRC is re-confirmed rather than
                // assumed, since CREATE below discards whatever it has of the
                // object this attempt is about to replace.
                writeCP([0x06, type])
                _ = try? await awaitResponse()
            }
            do {
                return try await sendOneObjectAttempt(type: type, chunk: chunk, baseOffset: baseOffset, baseCrc: baseCrc, cp: cp, pk: pk)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private func sendOneObjectAttempt(type: UInt8, chunk: Data, baseOffset: Int, baseCrc: UInt32,
                                       cp: CBCharacteristic, pk: CBCharacteristic) async throws -> UInt32 {
        var size = UInt32(chunk.count)
        writeCP([0x01, type] + withUnsafeBytes(of: &size) { Array($0) }) // create, little-endian size
        _ = try await awaitResponse()

        // chunked into MTU-sized packets and written with flow control (canSendWriteWithoutResponse /
        // peripheralIsReady), not fired back-to-back: CoreBluetooth silently drops writes once its
        // internal queue is full, which corrupts the object's CRC further down without this.
        var packets: [Data] = []
        var i = chunk.startIndex
        while i < chunk.endIndex {
            let end = chunk.index(i, offsetBy: min(pktMtu, chunk.distance(from: i, to: chunk.endIndex)))
            packets.append(chunk[i..<end])
            i = end
        }
        await writePackets(packets, pk: pk)

        writeCP([0x03]) // calculate checksum
        let csum = try await awaitResponse()
        guard csum.count >= 11 else { throw DfuError.badResponse(0xFE, nil) }
        let gotOffset = UInt32(csum[3]) | (UInt32(csum[4]) << 8) | (UInt32(csum[5]) << 16) | (UInt32(csum[6]) << 24)
        let gotCrc = UInt32(csum[7]) | (UInt32(csum[8]) << 8) | (UInt32(csum[9]) << 16) | (UInt32(csum[10]) << 24)
        let wantOffset = UInt32(baseOffset + chunk.count)
        let wantCrc = crc32(chunk, continuing: baseCrc)
        guard gotOffset == wantOffset else { throw DfuError.badResponse(0xFE, nil) }
        guard gotCrc == wantCrc else { throw DfuError.badResponse(0xFD, nil) }

        writeCP([0x04]) // execute
        _ = try await awaitResponse()
        return wantCrc
    }

    private func sendFirmware(_ firmware: Data, cp: CBCharacteristic, pk: CBCharacteristic) async throws {
        try await sendObject(type: 0x02, data: firmware, cp: cp, pk: pk)
    }

    /// Standard CRC-32 (zlib/PKZIP), continuable like Python's `zlib.crc32(data,
    /// crc)`: pass the previous call's return value as `continuing` to extend
    /// the same running CRC over more data. `continuing: 0` (the default) is
    /// equivalent to no previous data, matching zlib's own `crc32(data, 0)`.
    private func crc32(_ data: Data, continuing previous: UInt32 = 0) -> UInt32 {
        var crc: UInt32 = ~previous
        for b in data {
            crc ^= UInt32(b)
            for _ in 0..<8 {
                crc = (crc & 1 != 0) ? (crc >> 1) ^ 0xEDB88320 : crc >> 1
            }
        }
        return ~crc
    }
}

extension DfuClient: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            if central.state == .poweredOn, let c = readyContinuation { readyContinuation = nil; c.resume() }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                     advertisementData: [String: Any], rssi RSSI: NSNumber) {
        Task { @MainActor in
            central.stopScan()
            if let c = scanContinuation { scanContinuation = nil; c.resume(returning: peripheral) }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            if let c = connectContinuation { connectContinuation = nil; c.resume() }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            if let c = connectContinuation { connectContinuation = nil; c.resume(throwing: error ?? DfuError.noPeripheral) }
        }
    }

    // Without this, a mid-transfer disconnect (link drop, bootloader reset,
    // a step it rejected hard enough to hang up) left whichever continuation
    // was outstanding -- connect/service discovery/notify/write-ready --
    // suspended forever: run() never returned or threw, so the UI's status
    // text and progress bar just froze with no error, and nothing ever
    // reached the call site's `defer { model.dfuInProgress = false }`. That
    // stuck state is also what made the device look unreachable afterwards:
    // the only scan that can find a bootloader-mode peripheral again is the
    // one at the top of run(), and a hung Task never gets back there to retry.
    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            self.peripheral = nil
            self.controlPoint = nil
            self.packetChar = nil
            let err = DfuError.disconnected(error)
            if let c = connectContinuation { connectContinuation = nil; c.resume(throwing: err) }
            if let c = serviceContinuation { serviceContinuation = nil; c.resume(throwing: err) }
            if let c = notifyContinuation { notifyContinuation = nil; c.resume(throwing: err) }
            if let c = writeReadyContinuation { writeReadyContinuation = nil; c.resume() }
            // Only overwrite status while run() is still in flight (one of the
            // continuations above was genuinely outstanding). Once run() has
            // already thrown or returned, this disconnect is just the
            // bootloader rebooting out of DFU mode -- replacing e.g. "Device
            // rejected the step (result code 11)" with a generic "disconnected"
            // message here would erase the one piece of diagnostic text the
            // whole flash attempt produced.
            if !finished { status = err.errorDescription ?? "Disconnected" }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == CBUUID(string: "FE59") }) else {
            Task { @MainActor in if let c = serviceContinuation { serviceContinuation = nil; c.resume(throwing: DfuError.noMatch) } }
            return
        }
        peripheral.discoverCharacteristics([controlPointUUID, packetUUID], for: service)
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor in
            guard let chars = service.characteristics else {
                if let c = serviceContinuation { serviceContinuation = nil; c.resume(throwing: DfuError.noMatch) }
                return
            }
            for ch in chars {
                if ch.uuid == controlPointUUID { controlPoint = ch }
                if ch.uuid == packetUUID { packetChar = ch }
            }
            // Don't resolve yet: subscribing is async too, and the very next step writes a
            // command expecting a notified reply, so wait for didUpdateNotificationStateFor.
            guard let cp = controlPoint, packetChar != nil else {
                if let c = serviceContinuation { serviceContinuation = nil; c.resume(throwing: DfuError.noMatch) }
                return
            }
            peripheral.setNotifyValue(true, for: cp)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == controlPointUUID else { return }
        Task { @MainActor in
            guard let c = serviceContinuation else { return }
            serviceContinuation = nil
            if let error { c.resume(throwing: error) } else { c.resume() }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == controlPointUUID, let data = characteristic.value else { return }
        Task { @MainActor in
            if let c = notifyContinuation { notifyContinuation = nil; c.resume(returning: data) }
        }
    }

    nonisolated func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        Task { @MainActor in
            if let c = writeReadyContinuation { writeReadyContinuation = nil; c.resume() }
        }
    }
}
