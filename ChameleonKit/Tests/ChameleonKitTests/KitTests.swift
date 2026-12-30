import XCTest
@testable import ChameleonKit

final class FrameTests: XCTestCase {
    // vectors generated with the layout and LRC of chameleon_com.py
    func testEncode() {
        XCTAssertEqual(Frame(command: 1000).encoded, Data(hex: "11ef03e8000000001500"))
        XCTAssertEqual(Frame(command: 1003, data: Data([3])).encoded, Data(hex: "11ef03eb000000011103fd"))
        XCTAssertEqual(Frame(command: 1004, data: Data([2, 3, 0xE9])).encoded,
                       Data(hex: "11ef03ec000000030e0203e912"))
    }

    func testParseSplitWithNoise() {
        var p = FrameParser()
        let raw = [UInt8](Data(hex: "0011ff11ef03fb006800049603e90064b0")!)
        var out: [Frame] = []
        for b in raw { out += p.feed(Data([b])) }
        XCTAssertEqual(out, [Frame(command: 1019, status: 0x68, data: Data(hex: "03e90064")!)])
    }

    func testBadChecksumDropped() {
        var p = FrameParser()
        XCTAssertTrue(p.feed(Data(hex: "11ef03e8000000001501")!).isEmpty)
    }
}

@MainActor
final class ClientTests: XCTestCase {
    func testDemoRoundTrip() async throws {
        let c = Client(), demo = DemoTransport()
        c.attach(demo)
        let info = try await c.deviceInfo()
        XCTAssertEqual(info.millivolts, 4100)
        try await c.initSlot(2, .hf, type: 1100)
        try await c.setNick(2, .hf, "Test")
        let s = try await c.slots()
        XCTAssertEqual(s[2].hfType, 1100)
        XCTAssertEqual(s[2].hfNick, "Test")
        XCTAssertTrue(s[2].hfEnabled)
        let tags = try await c.scanHF14A()
        XCTAssertEqual(tags.first?.uid.hex, "DEADBEEF")
        let id = try await c.em410xEmuID()
        XCTAssertEqual(id.hex, "DEADBEEF88")
    }

    func testTimeout() async {
        final class Silent: Transport {
            var onReceive: ((Data) -> Void)?
            func write(_ data: Data) {}
        }
        let c = Client(), t = Silent()
        c.attach(t)
        do {
            _ = try await c.send(.getAppVersion, timeout: 0.1)
            XCTFail("no timeout")
        } catch {
            XCTAssertEqual(error as? ClientError, .timeout)
        }
    }
}
