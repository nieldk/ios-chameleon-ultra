import Foundation
import JavaScriptCore
import ChameleonKit

// Runs a user JavaScript script against the connected device using
// JavaScriptCore. `cu.send` bridges JS (synchronous) to the async transport by
// running the script on a background queue and blocking it on a semaphore while
// the device op runs elsewhere. Mirrors the Sailfish QJSEngine bridge.
final class ScriptEngine: ObservableObject {
    @Published var output: [String] = []
    @Published var running = false

    private let client: Client
    private let queue = DispatchQueue(label: "dk.sec1.chameleonultra.script")
    private let lock = NSLock()
    private var _cancelled = false

    init(client: Client) { self.client = client }

    func stop() { setCancelled(true) }

    func run(_ source: String) {
        guard !running else { return }
        running = true
        setCancelled(false)
        output = []
        queue.async { [weak self] in self?.execute(source) }
    }

    // MARK: - cancellation (touched from main + the script queue)
    private func setCancelled(_ v: Bool) { lock.lock(); _cancelled = v; lock.unlock() }
    private func isCancelled() -> Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }

    private func append(_ line: String) {
        DispatchQueue.main.async { self.output.append(line) }
    }

    // name(normalized) -> raw command id. Accepts "HF14A_SCAN" or "hf14aScan".
    private static let nameMap: [String: UInt16] = {
        var m = [String: UInt16]()
        for c in Cmd.allCases { m[normalize(String(describing: c))] = c.rawValue }
        return m
    }()
    private static func normalize(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "_", with: "")
    }

    private func resolveCmd(_ v: JSValue) -> UInt16? {
        if v.isNumber {
            let n = v.toInt32()
            return (n > 0 && n <= 0xFFFF) ? UInt16(n) : nil
        }
        guard v.isString, let raw = v.toString() else { return nil }
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.lowercased().hasPrefix("0x") { return UInt16(s.dropFirst(2), radix: 16) }
        if let dec = UInt16(s) { return dec }
        return Self.nameMap[Self.normalize(s)]
    }

    private static func cleanHex(_ s: String) -> Data {
        let hex = String(s.filter { $0.isHexDigit })
        let even = hex.count % 2 == 0 ? hex : String(hex.dropLast())
        return Data(hex: even) ?? Data()
    }

    // Holds the async result across the semaphore hand-off.
    private final class ResultBox: @unchecked Sendable {
        var value: [String: Any] = ["ok": false, "error": "no reply"]
    }

    private func execute(_ source: String) {
        guard let ctx = JSContext() else {
            append("error: no JS context"); finish(); return
        }
        ctx.exceptionHandler = { [weak self] _, exc in
            self?.append("error: " + (exc?.toString() ?? "exception"))
        }
        let cu = JSValue(newObjectIn: ctx)!

        let printFn: @convention(block) (String) -> Void = { [weak self] s in
            self?.append(s)
        }
        cu.setObject(printFn, forKeyedSubscript: "print" as NSString)

        let sleepFn: @convention(block) (Double) -> Void = { [weak self] ms in
            guard let self = self, !self.isCancelled(), ms > 0 else { return }
            Thread.sleep(forTimeInterval: ms / 1000.0)
        }
        cu.setObject(sleepFn, forKeyedSubscript: "sleep" as NSString)

        let cmdFn: @convention(block) (String) -> Int = { name in
            if let v = Self.nameMap[Self.normalize(name)] { return Int(v) }
            return -1
        }
        cu.setObject(cmdFn, forKeyedSubscript: "cmd" as NSString)

        let nameFn: @convention(block) (Int) -> String = { id in
            guard id >= 0, id <= 0xFFFF, let c = Cmd(rawValue: UInt16(id)) else { return "" }
            return String(describing: c)
        }
        cu.setObject(nameFn, forKeyedSubscript: "name" as NSString)

        // cu.send(cmd, hexPayload = "", timeoutMs = 1000) -> { ok, status, data, error }
        let sendFn: @convention(block) (JSValue, JSValue, JSValue) -> [String: Any] = { [weak self] cmdV, hexV, toV in
            guard let self = self else { return ["ok": false, "error": "engine gone"] }
            if self.isCancelled() { return ["ok": false, "error": "stopped"] }
            guard let id = self.resolveCmd(cmdV) else {
                return ["ok": false, "error": "unknown command: " + (cmdV.toString() ?? "")]
            }
            guard let cmd = Cmd(rawValue: id) else {
                return ["ok": false, "error": "unsupported command id \(id)"]
            }
            let hex = hexV.isString ? (hexV.toString() ?? "") : ""
            let payload = Self.cleanHex(hex)
            var ms = toV.isNumber ? toV.toDouble() : 0
            if ms <= 0 { ms = 1000 }

            let box = ResultBox()
            let sem = DispatchSemaphore(value: 0)
            Task {
                do {
                    let f = try await self.client.sendAnyStatus(cmd, payload, timeout: ms / 1000.0)
                    box.value = ["ok": true, "status": Int(f.status), "data": f.data.hex]
                } catch {
                    box.value = ["ok": false, "error": String(describing: error)]
                }
                sem.signal()
            }
            sem.wait()
            return box.value
        }
        cu.setObject(sendFn, forKeyedSubscript: "send" as NSString)

        ctx.setObject(cu, forKeyedSubscript: "cu" as NSString)
        ctx.evaluateScript(source)
        finish()
    }

    private func finish() {
        let stopped = isCancelled()
        DispatchQueue.main.async {
            self.running = false
            self.output.append(stopped ? "--- stopped ---" : "--- done ---")
        }
    }
}
