import ChameleonKit
import CoreBluetooth

struct Device: Identifiable {
    let id: UUID
    let name: String
    let peripheral: CBPeripheral
}

// Nordic UART Service
@MainActor
final class BLETransport: NSObject, ObservableObject, Transport {
    private static let service = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let tx = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let rx = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")

    @Published var devices: [Device] = []
    @Published var state = ""
    var onReceive: ((Data) -> Void)?
    var onReady: ((String) -> Void)?
    var onDisconnect: (() -> Void)?

    private lazy var central = CBCentralManager(delegate: self, queue: .main)
    private var peripheral: CBPeripheral?
    private var txChar: CBCharacteristic?
    private var chunks: [Data] = []
    private var wantScan = false
    /// The last peripheral actually connected to -- kept across a disconnect
    /// (unlike `peripheral`, which `reset()` clears) so `reconnect()` can
    /// reattach to the same device without a fresh scan.
    private var lastPeripheral: CBPeripheral?

    func scan() {
        wantScan = true
        devices = []
        guard central.state == .poweredOn else { return }
        state = "Scanning"
        central.scanForPeripherals(withServices: nil)
    }

    func connect(_ d: Device) {
        wantScan = false
        central.stopScan()
        state = "Connecting"
        peripheral = d.peripheral
        lastPeripheral = d.peripheral
        central.connect(d.peripheral)
    }

    /// Reattaches to the most recently connected peripheral directly, with no
    /// new scan -- the same CBPeripheral object stays valid across a reboot
    /// and `connect()` just waits until the device resumes advertising, which
    /// it does on its own once boot finishes.
    func reconnect() {
        guard let p = lastPeripheral else { return }
        wantScan = false
        state = "Reconnecting"
        peripheral = p
        central.connect(p)
    }

    func disconnect() {
        if let p = peripheral { central.cancelPeripheralConnection(p) }
    }

    func write(_ data: Data) {
        guard let p = peripheral else { return }
        let n = p.maximumWriteValueLength(for: .withoutResponse)
        chunks = stride(from: 0, to: data.count, by: n).map {
            data.subdata(in: $0..<min($0 + n, data.count))
        }
        drain()
    }

    private func drain() {
        guard let p = peripheral, let c = txChar else { return }
        while !chunks.isEmpty, p.canSendWriteWithoutResponse {
            p.writeValue(chunks.removeFirst(), for: c, type: .withoutResponse)
        }
    }

    private func reset() {
        peripheral = nil
        txChar = nil
        chunks = []
        onDisconnect?()
    }
}

extension BLETransport: @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        if c.state == .poweredOn {
            if wantScan { scan() }
        } else {
            state = "Bluetooth unavailable"
            if peripheral != nil { reset() }
        }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData ad: [String: Any], rssi: NSNumber) {
        let name = ad[CBAdvertisementDataLocalNameKey] as? String ?? p.name ?? ""
        let uuids = ad[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        // match on NUS too: the BLE name can be changed
        guard uuids.contains(Self.service) || name.localizedCaseInsensitiveContains("chameleon"),
              !devices.contains(where: { $0.id == p.identifier }) else { return }
        devices.append(Device(id: p.identifier, name: name, peripheral: p))
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        p.delegate = self
        p.discoverServices([Self.service])
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        reset()
        state = error?.localizedDescription ?? "Connect failed"
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        reset()
        state = error?.localizedDescription ?? ""
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == Self.service }) else { return disconnect() }
        p.discoverCharacteristics([Self.tx, Self.rx], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        txChar = s.characteristics?.first { $0.uuid == Self.tx }
        guard txChar != nil, let r = s.characteristics?.first(where: { $0.uuid == Self.rx })
        else { return disconnect() }
        p.setNotifyValue(true, for: r)
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        if error != nil {
            disconnect()
        } else {
            state = ""
            onReady?(p.name ?? "Chameleon")
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        if let v = c.value { onReceive?(v) }
    }

    func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) { drain() }
}
