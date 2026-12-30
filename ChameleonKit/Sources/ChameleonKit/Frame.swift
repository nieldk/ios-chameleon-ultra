import Foundation

// SOF | LRC1 | CMD(2) | STATUS(2) | LEN(2) | LRC2 | DATA | LRC3
public struct Frame: Equatable {
    public let command: UInt16
    public let status: UInt16
    public let data: Data

    public init(command: UInt16, status: UInt16 = 0, data: Data = Data()) {
        self.command = command
        self.status = status
        self.data = data
    }

    static let sof: UInt8 = 0x11
    static let maxData = 4096

    static func lrc<S: Sequence>(_ bytes: S) -> UInt8 where S.Element == UInt8 {
        0 &- bytes.reduce(0, &+)
    }

    public var encoded: Data {
        var f: [UInt8] = [Self.sof, 0]
        f[1] = Self.lrc(f.prefix(1))
        f += be16(command) + be16(status) + be16(UInt16(data.count))
        f.append(Self.lrc(f))
        f += data
        f.append(Self.lrc(f))
        return Data(f)
    }
}

public struct FrameParser {
    private var buf: [UInt8] = []
    public init() {}

    public mutating func reset() { buf.removeAll() }

    public mutating func feed(_ data: Data) -> [Frame] {
        buf += data
        var out: [Frame] = []
        while true {
            guard let start = buf.firstIndex(of: Frame.sof) else { buf.removeAll(); break }
            buf.removeFirst(start)
            guard buf.count >= 10 else { break }
            let len = Int(buf[6]) << 8 | Int(buf[7])
            // check the header before trusting LEN
            guard buf[1] == Frame.lrc(buf[0..<1]), buf[8] == Frame.lrc(buf[0..<8]),
                  len <= Frame.maxData else { buf.removeFirst(); continue }
            guard buf.count >= 10 + len else { break }
            guard buf[9 + len] == Frame.lrc(buf[0..<(9 + len)]) else { buf.removeFirst(); continue }
            out.append(Frame(command: UInt16(buf[2]) << 8 | UInt16(buf[3]),
                             status: UInt16(buf[4]) << 8 | UInt16(buf[5]),
                             data: Data(buf[9..<(9 + len)])))
            buf.removeFirst(10 + len)
        }
        return out
    }
}

func be16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }

public extension Data {
    var hex: String { map { String(format: "%02X", $0) }.joined() }

    init?(hex: String) {
        let c = Array(hex.filter { !$0.isWhitespace && $0 != ":" })
        guard c.count % 2 == 0 else { return nil }
        var out = [UInt8]()
        for i in stride(from: 0, to: c.count, by: 2) {
            guard let h = c[i].hexDigitValue, let l = c[i + 1].hexDigitValue else { return nil }
            out.append(UInt8(h << 4 | l))
        }
        self.init(out)
    }
}
