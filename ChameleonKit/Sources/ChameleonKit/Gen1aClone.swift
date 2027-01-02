import Foundation

// Writing a recovered MIFARE Classic dump onto a real blank tag -- as opposed
// to Emulator.swift's mf1WriteDump(), which writes into the Chameleon's own
// emulator memory (a slot). Two paths, mirroring the CLI's `hf mf clone`:
//   - keyed: normal per-sector authenticated writes (works on any tag that
//     still accepts the recovered keys, magic or not).
//   - gen1a: backdoor 0x40/0x43 unlock + 0xA0 raw writes, no keys needed or
//     used; the only way to rewrite block 0 (UID/BCC/SAK) on a Gen1a card.
extension Client {

    /// Backdoor stage1 (0x40, 7-bit) + stage2 (0x43) unlock. Retries the wakeup a
    /// few times -- a single 0x40/0x43 can miss on a weak coupling or a slow link.
    /// Returns Raw14AOptions ready for 0x30 (read) / 0xA0 (write) on the same,
    /// still-open RF session. Mirrors the CLI's `_gen1a_unlock`.
    public func gen1aUnlock(tries: Int = 5) async throws -> Raw14AOptions {
        var opt = Raw14AOptions()
        opt.activateField = true; opt.waitResponse = true; opt.appendCrc = false
        opt.autoSelect = false; opt.keepField = true; opt.checkResponseCrc = false

        func ack(_ d: Data?) -> Bool { d?.first == 0x0A }

        for attempt in 0..<tries {
            let stage1 = try? await hf14aRaw(opt, data: Data([0x40]), bitlen: 7, timeoutMs: 1000)
            if ack(stage1) {
                let stage2 = try? await hf14aRaw(opt, data: Data([0x43]), timeoutMs: 1000)
                if ack(stage2) {
                    opt.appendCrc = true
                    return opt
                }
            }
            if attempt + 1 < tries {
                // re-IDLE the card: drop the field so the next 0x40 (activateField)
                // re-powers it into a clean state for another wakeup attempt
                var drop = opt; drop.keepField = false; drop.waitResponse = false
                _ = try? await hf14aRaw(drop, timeoutMs: 100)
                opt.appendCrc = false
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        throw ClientError.badReply
    }

    public func gen1aDropField(_ opt: Raw14AOptions) async {
        var drop = opt; drop.keepField = false; drop.waitResponse = false
        _ = try? await hf14aRaw(drop, timeoutMs: 200)
    }

    /// Writes one 16-byte block through an already-unlocked gen1a session: 0xA0 +
    /// block (ACKed), then the 16 data bytes (ACKed) -- two raw frames per block,
    /// each expecting a 4-bit 0x0A.
    public func gen1aWriteBlock(_ opt: Raw14AOptions, block: UInt8, data: Data) async throws {
        guard data.count == 16 else { throw ClientError.badReply }
        guard (try? await hf14aRaw(opt, data: Data([0xA0, block])))?.first == 0x0A else {
            throw ClientError.badReply
        }
        guard (try? await hf14aRaw(opt, data: data))?.first == 0x0A else {
            throw ClientError.badReply
        }
    }

    /// Clones a full dump onto a Gen1a magic card through the backdoor, block 0
    /// (UID/BCC/SAK) included -- no keys needed or used. Mirrors the CLI's
    /// `hf mf clone --gen1a` / `cload`.
    public func gen1aWriteDump(_ blocks: [Data]) async throws {
        let opt = try await gen1aUnlock()
        do {
            for (i, d) in blocks.enumerated() {
                try await gen1aWriteBlock(opt, block: UInt8(i), data: d)
            }
        } catch {
            await gen1aDropField(opt)
            throw error
        }
        await gen1aDropField(opt)
    }

    /// Writes a full dump onto a real tag sector by sector using the recovered
    /// per-sector keys (normal authenticated write, not the gen1a backdoor --
    /// so it leaves block 0 alone and needs a tag that still accepts these
    /// keys). By default each trailer's ACL bytes are forced to the generic
    /// ff0780 so the tag stays writable afterwards, matching the CLI's `hf mf
    /// clone` default; pass writeAccess to write the original ACL bytes back
    /// verbatim instead (can brick the sector if they're wrong).
    public func writeKeyedDump(_ blocks: [Data], keyA: [Data?], keyB: [Data?], writeAccess: Bool = false) async throws {
        guard keyA.count == keyB.count else { throw ClientError.badReply }
        func firstBlock(_ s: Int) -> Int { s < 32 ? s * 4 : 128 + (s - 32) * 16 }
        func blockCount(_ s: Int) -> Int { s < 32 ? 4 : 16 }
        for s in 0..<keyA.count {
            let useB = keyA[s] == nil
            guard let key = useB ? keyB[s] : keyA[s] else { throw ClientError.badReply }
            let type: MfcKeyType = useB ? .b : .a
            let first = firstBlock(s), count = blockCount(s)
            for b in first..<(first + count) where b < blocks.count {
                var data = blocks[b]
                if b == first + count - 1, !writeAccess, data.count == 16 {
                    var bytes = [UInt8](data)
                    bytes.replaceSubrange(6..<9, with: [0xFF, 0x07, 0x80])
                    data = Data(bytes)
                }
                try await mf1WriteOneBlock(block: UInt8(b), type: type, key: key, blockData: data)
            }
        }
    }
}
