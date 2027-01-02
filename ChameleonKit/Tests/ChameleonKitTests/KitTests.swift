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
    }

    func testSlotDataRestoresActiveSlot() async throws {
        let c = Client()
        c.attach(DemoTransport())
        try await c.setActiveSlot(5)
        let d = try await c.slotData(try await c.slots())
        XCTAssertEqual(d[0]?.hf?.uid.hex, "DEADBEEF")
        XCTAssertEqual(d[0]?.lfID, "0102030405")
        XCTAssertNil(d[1])
        let active = try await c.activeSlot()
        XCTAssertEqual(active, 5)
    }

    func testSendAnyStatusReturnsFrameRegardlessOfStatus() async throws {
        let c = Client(); c.attach(DemoTransport())
        // getAppVersion replies with status success; sendAnyStatus returns it
        let f = try await c.sendAnyStatus(.getAppVersion)
        XCTAssertEqual(f.data, Data([2, 0]))
        // Cmd is CaseIterable (used by the scripting name map)
        XCTAssertTrue(Cmd.allCases.contains(.hf14aScan))
        XCTAssertGreaterThan(Cmd.allCases.count, 20)
    }

    func testTimeout() async {    func testTimeout() async {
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

@MainActor
final class StageTwoTests: XCTestCase {
    private func make() -> (Client, DemoTransport) {
        let c = Client(), d = DemoTransport()
        c.attach(d)
        return (c, d)
    }

    func testCloneAndT55Payloads() async throws {
        let (c, d) = make()
        try await c.clone(LFProtocol.of(100)!, Data(hex: "DEADBEEF88")!)
        XCTAssertEqual(d.log.last?.data.hex, "DEADBEEF8800000000202066665124364819920427")
        try await c.t55Write(block: 1, word: 0x11223344, password: 0xAABBCCDD)
        XCTAssertEqual(d.log.last?.data.hex, "011122334401AABBCCDD0000")
        let bits = try await c.t55Read(block: 0, rfN: 32)
        XCTAssertEqual(d.log.last?.data.hex, "0000000000000020000001014000")
        XCTAssertEqual(bits.count, 32)
    }

    func testEM410xPageAcceptsElectra() {
        let em = LFProtocol.of(100)!
        XCTAssertEqual(em.variant(for: "12345678901234121212121212").id, 104)
        XCTAssertEqual(em.variant(for: "1234567890").id, 100)
    }

    func testEveryProtocolRoundTrips() async throws {
        let (c, _) = make()
        for p in LFProtocol.all {
            if p.scan != nil {
                let id = try await c.scanLF(p)
                XCTAssertEqual(id.count, p.length, p.name)
            }
            if p.set != nil {
                let id = Data(repeating: 0x41, count: p.length)
                try await c.setEmuID(p, id)
                let back = try await c.emuID(p)
                XCTAssertEqual(back, id, p.name)
            }
        }
    }

    func testHIDPayload() {
        let h = HIDProx(format: 1, fc: 2, cn: 3)
        XCTAssertEqual(h.payload.hex, "01000000020000000003000000")
        XCTAssertEqual(HIDProx(h.payload), h)
    }

    func testSettings() async throws {
        let (c, _) = make()
        let old = try await c.settings()
        var new = old
        new.buttonB = 4
        new.pairingKey = "654321"
        try await c.apply(new, over: old)
        let back = try await c.settings()
        XCTAssertEqual(back, new)
    }

    func testEmulatorMemory() async throws {
        let (c, _) = make()
        try await c.mf1Write(block: 5, Data(repeating: 7, count: 16))
        let blocks = try await c.mf1Read(count: 64)
        XCTAssertEqual(blocks.count, 64)
        XCTAssertEqual(blocks[5], Data(repeating: 7, count: 16))
        let log = try await c.mf1DetectionLog()
        XCTAssertEqual(log.first?.block, 3)
        let pages = try await c.mfuPages()
        XCTAssertEqual(pages.count, 45)
        let a = try await c.antiColl()
        XCTAssertEqual(a.uid.hex, "DEADBEEF")
    }
}

@MainActor
final class CloneTests: XCTestCase {
    func testSectorLayout() {
        XCTAssertEqual(mf1SectorCount(1000), 5)
        XCTAssertEqual(mf1SectorCount(1001), 16)
        XCTAssertEqual(mf1SectorCount(1002), 32)
        XCTAssertEqual(mf1SectorCount(1003), 40)
        XCTAssertEqual(mf1SectorFirstBlock(0), 0)
        XCTAssertEqual(mf1SectorFirstBlock(15), 60)
        XCTAssertEqual(mf1SectorFirstBlock(32), 128)
        XCTAssertEqual(mf1SectorFirstBlock(39), 240)
        XCTAssertEqual(mf1SectorBlockCount(31), 4)
        XCTAssertEqual(mf1SectorBlockCount(32), 16)
        XCTAssertEqual(mf1SectorOf(block: 63), 15)
        XCTAssertEqual(mf1SectorOf(block: 128), 32)
        XCTAssertEqual(mf1SectorOf(block: 255), 39)
    }

    func testMf1SizeFromSAK() {
        // masked-SAK tree, matching PM3
        XCTAssertEqual(mf1SizeFromSAK(0x08).sectorCount, 16)
        XCTAssertEqual(mf1SizeFromSAK(0x01).sectorCount, 16)
        XCTAssertEqual(mf1SizeFromSAK(0x09).sectorCount, 5)
        XCTAssertEqual(mf1SizeFromSAK(0x18).sectorCount, 40)
        XCTAssertEqual(mf1SizeFromSAK(0x38).sectorCount, 40)
        XCTAssertEqual(mf1SizeFromSAK(0x19).sectorCount, 32)
        // a 1K Renfe reports SAK 0x10; the old table sized it as 2K
        XCTAssertEqual(mf1SizeFromSAK(0x10).sectorCount, 16)
        XCTAssertEqual(mf1SizeFromSAK(0x10).name, "1K")
        XCTAssertEqual(mf1SizeFromSAK(0x00).sectorCount, 16)
    }

    func testSectorMask() {
        // A set bit means "skip this (sector, key type)" -- verified against
        // mf1_toolbox_check_keys_of_sectors in mf1_toolbox.c, which only
        // enters its key-A check when that sector's bit is clear. So for 16
        // requested sectors, bits 0-31 (sectors 0-15, checked) stay clear and
        // the out-of-range tail (sectors 16-39) is set to skip. This test
        // used to assert the opposite -- the inverted reading that was the
        // actual bug fixed in mf1SectorMask; it was never updated to match.
        let m = [UInt8](mf1SectorMask(16))
        XCTAssertEqual(Array(m[0...3]), [0, 0, 0, 0])
        XCTAssertEqual(Array(m[4...9]), [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
    }

    func testMf1WriteDump() async throws {
        let c = Client(), demo = DemoTransport()
        c.attach(demo)
        let blocks = (0..<64).map { Data(repeating: UInt8($0 & 0xFF), count: 16) }
        try await c.mf1WriteDump(blocks)
        let read = try await c.mf1Read(count: 64)
        XCTAssertEqual(read, blocks)
    }
}
