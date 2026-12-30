import Foundation
import Network
import ChameleonKit

/// Localhost HTTP bridge for the Pebble Classic watch app (PebbleKit JS), ported
/// 1:1 from the Sailfish app's PebbleBridge (src/pebblebridge.cpp): the watch has
/// no NFC hardware, so its companion JS — running inside the separate Pebble/Rebble
/// iOS app — calls this phone-local server, which relays to the Chameleon Ultra
/// over BLE and back. Same port, endpoints, token-pairing scheme and MFC key
/// dictionary as the Sailfish version, so the existing Pebble watch app and its
/// nieldk/pebble-ChameleonUltra PKJS work against this app unchanged.
@MainActor
final class PebbleBridge: ObservableObject {
    @Published var enabled = false { didSet { enabled ? start() : stop() } }
    @Published var paired: Bool
    @Published var pairSecondsLeft = 0

    private static let port: NWEndpoint.Port = 8765
    private static let pairWindow: TimeInterval = 60
    // same dictionary as pebblebridge.cpp's KEYS[], common/default MFC keys
    private static let keys: [Data] = [
        "FFFFFFFFFFFF", "A0A1A2A3A4A5", "D3F7D3F7D3F7", "000000000000",
        "B0B1B2B3B4B5", "4D3A99C351DD", "1A982C7E459A", "AABBCCDDEEFF",
        "FC00018778F7", "0297927C0F77", "722BFCC5375F",
    ].map { Data(hex: $0)! }

    private let model: AppModel
    private var listener: NWListener?
    private var pairingDeadline: Date?
    private var pairTimer: Timer?
    private var busy = false

    init(model: AppModel) {
        self.model = model
        paired = !(UserDefaults.standard.string(forKey: "pebble.token") ?? "").isEmpty
    }

    func pair() {
        pairingDeadline = Date().addingTimeInterval(Self.pairWindow)
        pairTimer?.invalidate()
        pairTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tick()
    }

    private func tick() {
        guard let d = pairingDeadline else { pairSecondsLeft = 0; return }
        let left = d.timeIntervalSinceNow
        if left <= 0 {
            pairingDeadline = nil
            pairTimer?.invalidate()
            pairSecondsLeft = 0
        } else {
            pairSecondsLeft = Int(left.rounded(.up))
        }
    }

    private func start() {
        guard listener == nil else { return }
        guard let l = try? NWListener(using: .tcp, on: Self.port) else { enabled = false; return }
        l.newConnectionHandler = { [weak self] conn in
            Task { @MainActor in self?.accept(conn) }
        }
        l.start(queue: .main)
        listener = l
    }

    private func stop() {
        listener?.cancel()
        listener = nil
    }

    /// Loopback only, matching the Sailfish app's QHostAddress::LocalHost bind —
    /// NWListener itself binds all interfaces, so reject anything not from localhost.
    private func accept(_ conn: NWConnection) {
        guard case let .hostPort(host, _) = conn.endpoint, Self.isLoopback(host) else {
            conn.cancel(); return
        }
        conn.start(queue: .main)
        readHead(conn, Data())
    }

    private static func isLoopback(_ host: NWEndpoint.Host) -> Bool {
        switch host {
        case .ipv4(let a): return a.rawValue.first == 127 // 127.0.0.0/8
        case .ipv6(let a): return a.rawValue == Data([0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1]) // ::1
        case .name(let n, _): return n == "localhost"
        @unknown default: return false
        }
    }

    private func readHead(_ conn: NWConnection, _ soFar: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, _, error in
            Task { @MainActor in
                guard let self else { return }
                var buf = soFar
                if let data { buf += data }
                if let range = buf.range(of: Data("\r\n\r\n".utf8)) {
                    self.handle(requestLine: buf[..<range.lowerBound], conn: conn)
                } else if buf.count >= 4096 || error != nil || data == nil {
                    conn.cancel()
                } else {
                    self.readHead(conn, buf)
                }
            }
        }
    }

    private func handle(requestLine head: Data, conn: NWConnection) {
        guard let firstLine = String(data: head, encoding: .utf8)?
            .split(separator: "\r\n", maxSplits: 1).first else { conn.cancel(); return }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET",
              let comps = URLComponents(string: String(parts[1])) else {
            send(conn, status: "404 Not Found", body: "{}"); return
        }
        let path = comps.path
        let token = comps.queryItems?.first(where: { $0.name == "t" })?.value ?? ""

        switch path {
        case "/ping":
            send(conn, status: "200 OK", body: "{\"ok\":true}")
        case "/scan", "/read":
            guard authorize(token) else {
                sendJSON(conn, ["ok": false, "err": "Pair watch in the app"]); return
            }
            guard !busy else { sendJSON(conn, ["ok": false, "err": "Busy"]); return }
            var page = -1
            if path == "/read" {
                let p = Int(comps.queryItems?.first(where: { $0.name == "p" })?.value ?? "") ?? 0
                page = (0...63).contains(p) ? p : 0
            }
            busy = true
            Task {
                let result = await self.run(page: page)
                self.busy = false
                self.sendJSON(conn, result)
            }
        default:
            send(conn, status: "404 Not Found", body: "{}")
        }
    }

    private func authorize(_ token: String) -> Bool {
        guard token.count >= 16 else { return false }
        let d = UserDefaults.standard
        if token == d.string(forKey: "pebble.token") { return true }
        guard let deadline = pairingDeadline, deadline.timeIntervalSinceNow > 0 else { return false }
        d.set(token, forKey: "pebble.token")
        pairingDeadline = nil
        pairTimer?.invalidate()
        paired = true
        pairSecondsLeft = 0
        return true
    }

    // MARK: - Device orchestration (mirrors PebbleBridge::start/onReply in pebblebridge.cpp)

    private static func firstBlock(_ page: Int) -> Int { page * 4 }
    private static func trailerBlock(_ page: Int) -> Int {
        let b = firstBlock(page)
        return b < 128 ? b + 3 : (b | 15)
    }

    private func run(page: Int) async -> [String: Any] {
        let c = model.client
        var restore = false
        do {
            let wasReader = try await c.getDeviceMode()
            if !wasReader {
                try await c.setReaderMode(true)
                restore = true
            }
            defer {}
            var result = try await scanResult(c)
            if page >= 0, (result["ok"] as? Bool) == true {
                result.merge(try await readPage(c, page: page)) { _, new in new }
            }
            if restore { try? await c.setReaderMode(false) }
            return result
        } catch {
            if restore { try? await c.setReaderMode(false) }
            return ["ok": false, "err": (error as? LocalizedError)?.errorDescription ?? "\(error)"]
        }
    }

    private func scanResult(_ c: Client) async throws -> [String: Any] {
        let tags = try await c.scanHF14A()
        guard let tag = tags.first else { return ["ok": false, "err": "No tag"] }
        let (type, pages) = Self.tagType(sak: tag.sak)
        // PM3 displays ATQA byte-swapped from wire order
        let atqaSwapped = tag.atqa.count == 2 ? Data([tag.atqa[tag.atqa.startIndex + 1], tag.atqa[tag.atqa.startIndex]]) : tag.atqa
        return ["ok": true, "type": type, "pages": pages,
                "uid": Self.spacedHex(tag.uid), "atqa": Self.spacedHex(atqaSwapped),
                "sak": String(format: "%02X", tag.sak)]
    }

    private func readPage(_ c: Client, page: Int) async throws -> [String: Any] {
        let trailer = Self.trailerBlock(page)
        let keyA = try await c.mf1CheckKeysOnBlock(block: UInt8(trailer), type: .a, keys: Self.keys)
        let keyB = try await c.mf1CheckKeysOnBlock(block: UInt8(trailer), type: .b, keys: Self.keys)
        guard keyA != nil || keyB != nil else { return ["ok": false, "err": "No default key"] }

        var rows: [String] = []
        for i in 0..<4 {
            let block = UInt8(Self.firstBlock(page) + i)
            var data: Data?
            var usedB = keyA == nil
            if let k = usedB ? keyB : keyA {
                data = try? await c.mf1ReadOneBlock(block: block, type: usedB ? .b : .a, key: k)
            }
            if data == nil, !usedB, let kb = keyB {
                usedB = true
                data = try? await c.mf1ReadOneBlock(block: block, type: .b, key: kb)
            }
            if let d = data, d.count == 16 {
                var text = d.hex.uppercased()
                if Int(block) == trailer {
                    text = Self.withTrailerKeys(text, keyA: keyA, keyB: keyB)
                }
                rows.append(text)
            } else {
                rows.append(String(repeating: "-", count: 32))
            }
        }
        let block = Self.firstBlock(page)
        let sector = block < 128 ? block / 4 : 32 + (block - 128) / 16
        return ["sector": sector, "block": block, "data": rows]
    }

    private static func withTrailerKeys(_ hex32: String, keyA: Data?, keyB: Data?) -> String {
        var s = Array(hex32)
        let a = (keyA?.hex.uppercased()).map(Array.init) ?? Array(repeating: "-", count: 12)
        s.replaceSubrange(0..<12, with: a)
        if let kb = keyB?.hex.uppercased() { s.replaceSubrange(20..<32, with: Array(kb)) }
        return String(s)
    }

    private static func tagType(sak: UInt8) -> (String, Int) {
        switch sak {
        case 0x08: return ("MFC 1K", 16)
        case 0x09: return ("MFC Mini", 5)
        case 0x18: return ("MFC 4K", 64)
        case 0x28: return ("MFC 1K + 14443-4", 16)
        case 0x38: return ("MFC 4K + 14443-4", 64)
        default: return ("not MFC", 0)
        }
    }

    private static func spacedHex(_ d: Data) -> String {
        d.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    // MARK: - HTTP plumbing

    private func sendJSON(_ conn: NWConnection, _ obj: [String: Any]) {
        let body = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        send(conn, status: "200 OK", body: String(data: body, encoding: .utf8) ?? "{}")
    }

    private func send(_ conn: NWConnection, status: String, body: String) {
        let head = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
        conn.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in conn.cancel() })
    }
}
