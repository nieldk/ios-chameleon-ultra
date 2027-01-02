import Foundation

/// Stored identity of one slot.
public struct SlotData: Equatable {
    public var hf: AntiColl?    // nil when the slot holds no HF identity
    public var lfID: String?
    public init() {}
}

@MainActor
public extension Client {
    /// Firmware only exposes the active slot's data, so select each slot in
    /// turn and restore the original, like the CLI's `hw slot list`.
    func slotData(_ slots: [Slot]) async throws -> [Int: SlotData] {
        let original = try await activeSlot()
        var current = original
        var out: [Int: SlotData] = [:]
        do {
            for s in slots where s.hfType != 0 || s.lfType != 0 {
                try Task.checkCancellation()
                if s.id != current {
                    try await setActiveSlot(s.id)
                    current = s.id
                }
                out[s.id] = try await activeSlotData(s)
            }
        } catch {
            if current != original { try? await setActiveSlot(original) }
            throw error
        }
        if current != original { try await setActiveSlot(original) }
        return out
    }

    private func activeSlotData(_ s: Slot) async throws -> SlotData {
        var d = SlotData()
        if s.hfType == 4000 {
            // image starts with the UID, LSB first
            if let image = try await stored({ try await self.st25tbGetEmuData() }), image.count >= 8 {
                var a = AntiColl()
                a.uid = Data(image.prefix(8).reversed())
                d.hf = a
            }
        } else if s.hfType != 0 {
            if let a = try await stored({ try await self.antiColl() }), !a.uid.isEmpty { d.hf = a }
        }
        if s.lfType == 400 {
            let pages = try await stored({ try await self.hitag2Emu() })
            d.lfID = pages?.first?.hex
        } else if let p = LFProtocol.of(s.lfType), p.get != nil,
                  let id = try await stored({ try await self.emuID(p) }), !id.isEmpty {
            d.lfID = p.format(id)
        }
        return d
    }

    // a status error means nothing stored; link errors still propagate
    private func stored<T>(_ op: @MainActor () async throws -> T) async throws -> T? {
        do { return try await op() } catch let e as ClientError {
            if case .status = e { return nil }
            throw e
        }
    }
}
