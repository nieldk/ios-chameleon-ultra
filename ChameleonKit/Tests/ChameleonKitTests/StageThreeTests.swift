import Testing
@testable import ChameleonKit
import Foundation

@MainActor
struct StageThreeTests {
    @Test func rawAntiCollEncoding() async throws {
        let demo = DemoTransport()
        let c = Client(); c.attach(demo)
        _ = try await c.hf14aRaw(.init(), data: Data([0x30, 0x00]), timeoutMs: 200)
        guard let f = demo.log.last else { Issue.record("no frame"); return }
        #expect(f.command == Cmd.hf14aRaw.rawValue)
        // flags byte: activate|wait|crc|autoSelect|checkCrc set, keepField clear -> 0b11110100 = 0xF4
        #expect(f.data[0] == 0xF4)
        #expect(f.data[1] == 0x00 && f.data[2] == 200) // timeout be16
        #expect(f.data[3] == 0x00 && f.data[4] == 16)  // bitlen be16 = 2 bytes * 8
        #expect(f.data[5...6] == Data([0x30, 0x00]))
    }

    @Test func mf1ReadOneBlockEncoding() async throws {
        let demo = DemoTransport()
        let c = Client(); c.attach(demo)
        let key = Data([0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
        _ = try? await c.mf1ReadOneBlock(block: 4, type: .a, key: key)
        guard let f = demo.log.last else { Issue.record("no frame"); return }
        #expect(f.command == Cmd.mf1ReadOneBlock.rawValue)
        #expect(f.data == Data([0x60, 4]) + key)
    }

    @Test func mf1WriteOneBlockEncoding() async throws {
        let demo = DemoTransport()
        let c = Client(); c.attach(demo)
        let key = Data(repeating: 0xAA, count: 6)
        let block = Data(repeating: 0x11, count: 16)
        _ = try? await c.mf1WriteOneBlock(block: 1, type: .b, key: key, blockData: block)
        guard let f = demo.log.last else { Issue.record("no frame"); return }
        #expect(f.data == Data([0x61, 1]) + key + block)
    }

    @Test func checkKeysOnBlockEncoding() async throws {
        let demo = DemoTransport()
        let c = Client(); c.attach(demo)
        let keys = [Data(repeating: 0, count: 6), Data(repeating: 0xFF, count: 6)]
        _ = try? await c.mf1CheckKeysOnBlock(block: 0, type: .a, keys: keys)
        guard let f = demo.log.last else { Issue.record("no frame"); return }
        #expect(f.data == Data([0, 0x60, 2]) + keys[0] + keys[1])
    }

    @Test func darksideStatusMapping() {
        #expect(DarksideStatus(rawValue: 0) == .ok)
        #expect(DarksideStatus(rawValue: 2) == .luckyAuthOk)
        #expect(DarksideStatus(rawValue: 9) == nil)
    }

    @Test func mf0UlcAuthEncoding() async throws {
        let demo = DemoTransport()
        let c = Client(); c.attach(demo)
        let key = Data(repeating: 0x42, count: 16)
        _ = try? await c.mf0UlcAuth(key16: key)
        #expect(demo.log.last?.data == key)
    }

    @Test func staticResponseEncoding() async throws {
        let demo = DemoTransport()
        let c = Client(); c.attach(demo)
        try? await c.hf14a4AddStaticResponse(cmd: Data([0x30, 0x04]), resp: Data([0xDE, 0xAD, 0xBE, 0xEF]))
        guard let f = demo.log.last else { Issue.record("no frame"); return }
        #expect(f.data == Data([2, 0x30, 0x04, 0x00, 0x04, 0xDE, 0xAD, 0xBE, 0xEF]))
    }
}
