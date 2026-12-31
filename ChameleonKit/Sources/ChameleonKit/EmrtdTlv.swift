import Foundation

/// Minimal BER-TLV walker for ICAO 9303 files. Direct port of the Sailfish
/// app's src/emrtdtlv.h.
public enum EmrtdTlv {
    public struct Item {
        public let tag: UInt32
        public let value: Data
        public let raw: Data
    }

    /// Stops at the first malformed or truncated element, matching the
    /// original (a defensive choice for chip data, not an error).
    public static func items(_ buf: Data) -> [Item] {
        var out: [Item] = []
        let bytes = [UInt8](buf)
        let size = bytes.count
        var pos = 0
        while pos < size {
            let start = pos
            var tag = UInt32(bytes[pos]); pos += 1
            if (tag & 0x1F) == 0x1F {
                while pos < size {
                    let b = bytes[pos]; pos += 1
                    tag = (tag << 8) | UInt32(b)
                    if (b & 0x80) == 0 { break }
                }
            }
            guard pos < size else { break }
            var len = UInt32(bytes[pos]); pos += 1
            if (len & 0x80) != 0 {
                let n = Int(len & 0x7F)
                guard n != 0, n <= 3, pos + n <= size else { break }
                len = 0
                for _ in 0..<n { len = (len << 8) | UInt32(bytes[pos]); pos += 1 }
            }
            guard len <= UInt32(size - pos) else { break }
            let l = Int(len)
            let value = Data(bytes[pos..<(pos + l)])
            let raw = Data(bytes[start..<(pos + l)])
            out.append(Item(tag: tag, value: value, raw: raw))
            pos += l
        }
        return out
    }

    public static func first(_ buf: Data, _ tag: UInt32) -> Data {
        for it in items(buf) where it.tag == tag { return it.value }
        return Data()
    }

    /// Value of the file's outer template.
    public static func body(_ data: Data) -> Data {
        items(data).first?.value ?? Data()
    }
}
