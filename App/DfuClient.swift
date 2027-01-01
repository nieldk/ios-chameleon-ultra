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

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
    }

    enum DfuError: LocalizedError {
        case badPackage, noMatch, writeFailed, badResponse(UInt8), noPeripheral, disconnected(Error?)
        var errorDescription: String? {
            switch self {
            case .badPackage: return "Not a valid DFU package (missing manifest.json)"
            case .noMatch: return "No device advertising the DFU service was found"
            case .writeFailed: return "BLE write failed"
            case .badResponse(let r): return "Device rejected the step (result code \(r))"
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
        guard b.count >= 3, b[0] == 0x60 else { throw DfuError.badResponse(0xFF) }
        guard b[2] == 0x01 else { throw DfuError.badResponse(b[2]) }
        return b
    }

    /// type: 0x01 = command (init packet), 0x02 = data (firmware chunk-object)
    private func sendObject(type: UInt8, data: Data, cp: CBCharacteristic, pk: CBCharacteristic) async throws {
        // Select, to learn the object's max size (how the bootloader wants it chunked)
        writeCP([0x06, type])
        let sel = try await awaitResponse()
        let maxSize = sel.count >= 7 ? UInt32(sel[3]) | (UInt32(sel[4]) << 8) | (UInt32(sel[5]) << 16) | (UInt32(sel[6]) << 24) : UInt32(data.count)
        var sent = 0
        while sent < data.count {
            let n = min(Int(maxSize), data.count - sent)
            let chunk = data.subdata(in: sent..<(sent + n))
            try await sendOneObject(type: type, chunk: chunk, cp: cp, pk: pk)
            sent += n
            if type == 0x02 { progress = min(0.99, Double(sent) / Double(max(data.count, 1))) }
        }
    }

    private func sendOneObject(type: UInt8, chunk: Data, cp: CBCharacteristic, pk: CBCharacteristic) async throws {
        var size = UInt32(chunk.count)
        writeCP([0x01, type] + withUnsafeBytes(of: &size) { Array($0) }) // create, little-endian size
        _ = try await awaitResponse()

        // chunked into MTU-sized packets and written with flow control (canSendWriteWithoutResponse /
        // peripheralIsReady), not fired back-to-back: CoreBluetooth silently drops writes once its
        // internal queue is full, which corrupts the object's CRC further down without this.
        let mtu = peripheral?.maximumWriteValueLength(for: .withoutResponse) ?? 20
        var packets: [Data] = []
        var i = chunk.startIndex
        while i < chunk.endIndex {
            let end = chunk.index(i, offsetBy: min(mtu, chunk.distance(from: i, to: chunk.endIndex)))
            packets.append(chunk[i..<end])
            i = end
        }
        await writePackets(packets, pk: pk)

        writeCP([0x03]) // calculate checksum
        let csum = try await awaitResponse()
        guard csum.count >= 11 else { throw DfuError.badResponse(0xFE) }
        let gotCrc = UInt32(csum[7]) | (UInt32(csum[8]) << 8) | (UInt32(csum[9]) << 16) | (UInt32(csum[10]) << 24)
        let wantCrc = crc32(chunk)
        guard gotCrc == wantCrc else { throw DfuError.badResponse(0xFD) }

        writeCP([0x04]) // execute
        _ = try await awaitResponse()
    }

    private func sendFirmware(_ firmware: Data, cp: CBCharacteristic, pk: CBCharacteristic) async throws {
        try await sendObject(type: 0x02, data: firmware, cp: cp, pk: pk)
    }

    private func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for b in data {
            crc ^= UInt32(b)
            for _ in 0..<8 {
                crc = (crc & 1 != 0) ? (crc >> 1) ^ 0xEDB88320 : crc >> 1
            }
        }
        return crc ^ 0xFFFFFFFF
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
            status = err.errorDescription ?? "Disconnected"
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
