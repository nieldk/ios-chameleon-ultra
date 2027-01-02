import ChameleonKit
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    let client = Client()
    let ble = BLETransport()
    private var demo: DemoTransport?
    lazy var pebbleBridge = PebbleBridge(model: self)
    /// App-lifetime, not page-scoped -- matches Sailfish's ChameleonBle, which
    /// owns a single GdbClient for the whole app session rather than one tied
    /// to GdbPage's lifetime. GdbGatewayView must be given this instance (not
    /// construct its own) so arming survives navigating to another tab: the
    /// device stays armed ("other pages pause until you disarm here, with the
    /// button, or by rebooting the device" -- GdbPage.qml's own help text)
    /// until the user actually disarms it, not until the view happens to
    /// disappear.
    lazy var gdbSession = GdbRspSession(client: client)
    lazy var scriptEngine = ScriptEngine(client: client)

    @Published var connected = false
    @Published var name = ""
    @Published var info = DeviceInfo()
    @Published var slots: [Slot] = []
    @Published var slotData: [Int: SlotData] = [:]
    @Published var readingSlots = false
    @Published var active = 0
    @Published var error: String?

    /// Set while FirmwareUpdateView is driving a DFU flash. Entering the
    /// Nordic bootloader deliberately disconnects the main BLE link (it's
    /// the whole point -- the device reboots into DfuClient's own, separate
    /// CoreBluetooth connection to flash it), so `connected` flipping to
    /// false here must NOT snap the UI back to ConnectView and abandon the
    /// in-flight flash the way an unexpected drop should.
    @Published var dfuInProgress = false

    /// MIFARE Classic keys recovered this session (Autopwn/Nested/Darkside/manual),
    /// deduplicated. Persisted to disk via saveFoundKeys()/loadFoundKeys(), mirroring
    /// the Sailfish app's chameleon-found.keys workflow.
    @Published var foundKeys: Set<Data> = []

    func addFoundKeys<S: Sequence>(_ keys: S) where S.Element == Data {
        for k in keys where k.count == 6 { foundKeys.insert(k) }
    }

    private var foundKeysFileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("chameleon-found.keys")
    }

    /// Writes all session-found keys to disk, one uppercase hex key per line
    /// (plus a leading "# ..." comment), matching the Sailfish app's file format
    /// so a dump can be shared between the two clients.
    @discardableResult
    func saveFoundKeys() -> Bool {
        guard !foundKeys.isEmpty else { return false }
        let text = "# ios-chameleon-ultra found keys\n"
            + foundKeys.sorted { $0.hex < $1.hex }.map { $0.hex }.joined(separator: "\n") + "\n"
        return (try? text.write(to: foundKeysFileURL, atomically: true, encoding: .utf8)) != nil
    }

    /// Loads keys previously saved by saveFoundKeys() (or compatible with the
    /// Sailfish app's chameleon-found.keys: one 12-hex-char key per line, "#" comments
    /// and anything else ignored), merging them into foundKeys. Returns the keys loaded.
    @discardableResult
    func loadFoundKeys() -> [Data] {
        guard let text = try? String(contentsOf: foundKeysFileURL, encoding: .utf8) else { return [] }
        var loaded: [Data] = []
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.count == 12, !line.hasPrefix("#"), let d = bytes(line, 6) else { continue }
            loaded.append(d)
        }
        addFoundKeys(loaded)
        return loaded
    }

    init() {
        ble.onReady = { [weak self] n in
            guard let self else { return }
            self.client.attach(self.ble)
            self.start(n)
        }
        ble.onDisconnect = { [weak self] in self?.dropped() }
    }

    func startDemo() {
        let d = DemoTransport()
        demo = d
        client.attach(d)
        start("Demo")
    }

    func disconnect() {
        if demo != nil { dropped() } else { ble.disconnect() }
    }

    private func start(_ n: String) {
        name = n
        connected = true
        run { try await self.refresh() }
    }

    private func dropped() {
        client.detach()
        demo = nil
        connected = false
        slots = []
        slotData = [:]
        info = DeviceInfo()
        // Matches Sailfish's connectedChanged handler exactly:
        // `if (!m_connected) { m_gdb->setActive(false); m_gdbArmStep = 0; }`.
        // Whether the device itself is still armed after this disconnect is
        // a separate question this can't answer (and pressing "Arm Gateway"
        // again is always a safe way to resync either way -- re-triggering
        // an already-armed gateway is a harmless no-op on the firmware side).
        // The session's log is untouched by leaveLocally(), so it stays
        // visible on reconnect regardless (GdbGatewayView no longer gates
        // the Console section on `armed`).
        if gdbSession.armed { gdbSession.leaveLocally() }

        if expectRebootDisconnect {
            expectRebootDisconnect = false
            ble.reconnect()
        }
    }

    /// Set just before sending `monitor reset` from the GDB gateway screen,
    /// so the disconnect it causes (device reboots, BLE link drops) triggers
    /// an automatic reconnect instead of leaving the user stuck on
    /// ConnectView. `monitor disarm`'s deferred exit doesn't reliably leave
    /// the gateway on current firmware (confirmed on hardware), so rebooting
    /// is now the one real way to leave it -- this is what makes that a
    /// single button rather than "reboot, then reconnect by hand".
    var expectRebootDisconnect = false

    func refresh() async throws {
        info = try await client.deviceInfo()
        active = try await client.activeSlot()
        slots = try await client.slots()
    }

    /// Reads stored UIDs/IDs; pass one slot to update just that one.
    func loadSlotData(only index: Int? = nil) async {
        guard connected, !readingSlots else { return }
        readingSlots = true
        defer { readingSlots = false }
        do {
            if slots.isEmpty { slots = try await client.slots() }
            let wanted = slots.filter { index == nil || $0.id == index }
            let data = try await client.slotData(wanted)
            for s in wanted { slotData[s.id] = data[s.id] }
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    func run(_ op: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await op() } catch { self.error = error.localizedDescription }
        }
    }
}
