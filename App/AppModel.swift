import ChameleonKit
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    let client = Client()
    let ble = BLETransport()
    private var demo: DemoTransport?
    lazy var pebbleBridge = PebbleBridge(model: self)

    @Published var connected = false
    @Published var name = ""
    @Published var info = DeviceInfo()
    @Published var slots: [Slot] = []
    @Published var active = 0
    @Published var error: String?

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
        info = DeviceInfo()
    }

    func refresh() async throws {
        info = try await client.deviceInfo()
        active = try await client.activeSlot()
        slots = try await client.slots()
    }

    func run(_ op: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await op() } catch { self.error = error.localizedDescription }
        }
    }
}
