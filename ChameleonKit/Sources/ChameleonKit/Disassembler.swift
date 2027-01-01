import CCapstoneARM
import Foundation

/// One decoded Thumb-2 instruction, shaped to match what Sailfish's
/// `GdbClient::decode()` (gdbclient.cpp) builds per row: a hex address, the
/// raw bytes re-split into Thumb halfwords the way objdump prints them
/// ("f3c0 2002"), and the mnemonic + operands as one string.
public struct DisasmLine: Identifiable {
    public let addr: String   // "0x" + 8 hex digits, matching GdbRsp's other addr formatting
    public let bytes: String
    public let text: String
    public var id: String { addr }
}

public enum Disassembler {
    /// Thumb-2 (Cortex-M4F) disassembly via the bundled Capstone ARM backend
    /// -- same engine, same mode, same options as GdbClient::decode(), just
    /// reached through a small C shim (CCapstoneARM/capstone_shim.c) so this
    /// side never has to touch Capstone's fixed-size C struct fields
    /// directly. `code` is raw memory read from the device (via GdbRsp's
    /// `readMemory`); `base` is the address that memory was read from.
    public static func decodeThumb2(_ code: [UInt8], base: UInt32) -> [DisasmLine] {
        guard !code.isEmpty else { return [] }
        // Worst case is all-2-byte Thumb instructions -- one row per 2 bytes.
        let maxRows = max(1, code.count / 2 + 1)
        // CUInsn (an imported C struct) has no zero-arg initializer, so this
        // allocates and zero-fills raw storage for the shim to write into
        // directly, rather than constructing placeholder Swift values first.
        let raw = UnsafeMutableRawBufferPointer.allocate(
            byteCount: maxRows * MemoryLayout<CUInsn>.stride,
            alignment: MemoryLayout<CUInsn>.alignment)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0)
        let out = raw.bindMemory(to: CUInsn.self)

        let written = code.withUnsafeBufferPointer { buf in
            cu_disasm_thumb2(buf.baseAddress, buf.count, base, out.baseAddress, out.count)
        }

        return out.prefix(Int(written)).map { row in
            let hex = cString(row.hex)
            // Re-split the hex bytes into Thumb halfwords, byte-swapped
            // within each halfword, the same way Sailfish's decode() prints
            // them ("f3c0 2002" rather than "c0 f3 02 20").
            var halfwords: [String] = []
            var i = hex.startIndex
            while let lo = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex), lo <= hex.endIndex {
                guard let hi = hex.index(lo, offsetBy: 2, limitedBy: hex.endIndex) else { break }
                halfwords.append(String(hex[lo..<hi]).uppercased() + String(hex[i..<lo]).uppercased())
                i = hi
            }
            return DisasmLine(
                addr: "0x" + String(format: "%08X", row.address),
                bytes: halfwords.joined(separator: " "),
                text: cString(row.text)
            )
        }
    }
}

/// Reads a fixed-size C char array (imported by Swift as an opaque tuple of
/// CChar, since there's no single-field conversion for `char[N]`) as a
/// Swift String, relying on the shim having NUL-terminated it.
private func cString<T>(_ tuple: T) -> String {
    withUnsafeBytes(of: tuple) { raw in
        String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
    }
}
