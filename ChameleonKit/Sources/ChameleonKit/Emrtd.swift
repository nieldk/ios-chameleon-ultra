import Foundation
import CryptoKit

// MARK: - ICAO 9303 ePassport/eID reader (`hf emrtd info`).
//
// Ported from the upstream firmware/CLI repo's own reference implementation
// -- software/script/cli_hf_emrtd.py + emrtd_lds.py -- not the Sailfish
// C++ reader. That Python tool is itself what ChameleonKit's
// hf14b4ReaderApdu/hf14b4EmrtdPace/hf14b4EmrtdSm/hf14b4EmrtdBac bindings
// were checked against (same command ids: CMD_APDU=2027, CMD_PACE=2030,
// CMD_BAC=2029, CMD_SM=2032), and it is both more complete than the
// Sailfish reader (it also does BAC, and the unauthenticated EF.COM probe
// when PACE isn't offered or no credentials are given) and the one place
// every numeric detail below (PACE failure-step table, SM op codes, DER
// offsets, MRZ field layout, ISO 19794-5 face header) has been confirmed
// against real hardware (see that file's own comments, e.g. the EF.COM
// SELECT EF access-protection case fixed there 2026-12-25).
//
// The Python original is a synchronous CLI; this is a linear async/await
// port of the exact same steps (`hf14b4ReaderApdu`/`hf14b4EmrtdPace`/
// `hf14b4EmrtdBac`/`hf14b4EmrtdSm` are already async in ChameleonKit).
//
// NOT yet ported: EF.SOD's cryptographic signature and CSCA-chain check
// (emrtd_sod.py's from-scratch RSA/ECDSA verifier over explicit curve
// parameters -- passport certs reject on common crypto libraries including
// iOS's Security framework, which is why that file reimplements RSA/ECDSA
// from raw big-integer math). That needs a BigUInt + modexp + EC point
// arithmetic port with its own unit tests against known vectors before it
// can be trusted (no local Swift toolchain here to check bignum math by
// hand) -- tracked separately. What IS ported here: the per-DG hash-list
// check (does each data group on the chip match the hash EF.SOD declares
// for it, which is pure TLV parsing + hashing, no signature math needed)
// and the signer certificate's own subject/issuer/validity display (pure
// ASN.1 field extraction, also no signature math).

public struct EmrtdRow: Sendable, Identifiable {
    public let id = UUID()
    public let label: String
    public let value: String
}

public struct EmrtdSection: Sendable, Identifiable {
    public let id = UUID()
    public let title: String
    public let rows: [EmrtdRow]
    public let image: Data?
}

public struct EmrtdInput: Sendable {
    public var docNumber = ""
    public var birth = ""
    public var expiry = ""
    public var can = ""
    public var mrzLine2 = ""
    public var fast = false
    public init() {}
}

// MARK: - Constants

private let emrtdChunk = 21          // one unchained T=CL block's READ BINARY data
private let emrtdMaxChunks = 12
private let emrtdSmChunk = 1024
private let emrtdSmHead = 8
private let selectAidMrtd = Data([0x00, 0xA4, 0x04, 0x0C, 0x07, 0xA0, 0x00, 0x00, 0x02, 0x47, 0x10, 0x01])
private let efCardAccess: UInt16 = 0x011C
private let efCom: UInt16 = 0x011E
private let efSod: UInt16 = 0x011D
private let sw9000 = Data([0x90, 0x00])

// MARK: - APDU / DER helpers

private func selectEf(_ fid: UInt16) -> Data {
    Data([0x00, 0xA4, 0x02, 0x0C, 0x02, UInt8(fid >> 8), UInt8(fid & 0xFF)])
}
private func readBinaryApdu(_ off: Int, _ len: Int) -> Data {
    Data([0x00, 0xB0, UInt8((off >> 8) & 0xFF), UInt8(off & 0xFF), UInt8(len)])
}

/// (tag, value, nextPos) for one DER TLV at pos, or nil if too short/malformed.
private func derTlv(_ buf: [UInt8], _ pos: Int) -> (tag: UInt8, value: ArraySlice<UInt8>, next: Int)? {
    guard pos < buf.count, pos + 1 < buf.count else { return nil }
    let tag = buf[pos]
    let firstLen = buf[pos + 1]
    var length: Int; var vpos: Int
    if (firstLen & 0x80) == 0 { length = Int(firstLen); vpos = pos + 2 }
    else {
        let n = Int(firstLen & 0x7F)
        guard n > 0, pos + 2 + n <= buf.count else { return nil }
        var l = 0
        for i in 0..<n { l = (l << 8) | Int(buf[pos + 2 + i]) }
        length = l; vpos = pos + 2 + n
    }
    guard vpos + length <= buf.count else { return nil }
    return (tag, buf[vpos..<(vpos + length)], vpos + length)
}

/// Tag + declared length at pos, without requiring the value bytes to be
/// present yet (unlike derTlv) -- used to size a file from its first chunk.
private func derHeader(_ buf: Data) -> (tag: UInt8, length: Int, headerLen: Int)? {
    let b = [UInt8](buf)
    guard b.count >= 2 else { return nil }
    let tag = b[0]; let firstLen = b[1]
    if (firstLen & 0x80) == 0 { return (tag, Int(firstLen), 2) }
    let n = Int(firstLen & 0x7F)
    guard n > 0, b.count >= 2 + n else { return nil }
    var len = 0
    for i in 0..<n { len = (len << 8) | Int(b[2 + i]) }
    return (tag, len, 2 + n)
}

private func oidText(_ oid: ArraySlice<UInt8>) -> String {
    guard !oid.isEmpty else { return "" }
    var arcs: [Int] = []
    let first = min(Int(oid.first!) / 40, 2)
    arcs = [first, Int(oid.first!) - 40 * first]
    var n = 0
    for b in oid.dropFirst() {
        n = (n << 7) | Int(b & 0x7F)
        if (b & 0x80) == 0 { arcs.append(n); n = 0 }
    }
    return arcs.map(String.init).joined(separator: ".")
}

private struct SecurityInfo { var oidBytes = Data(); var oid = ""; var version = -1; var param = -1 }

private let oidPrefixes: [(String, String)] = [
    ("0.4.0.127.0.7.2.2.1", "Chip Authentication public key"),
    ("0.4.0.127.0.7.2.2.4", "PACE"),
    ("0.4.0.127.0.7.2.2.3", "Chip Authentication"),
    ("0.4.0.127.0.7.2.2.2", "Terminal Authentication"),
]
private func classifyOid(_ oid: String) -> String? {
    for (prefix, name) in oidPrefixes where oid == prefix || oid.hasPrefix(prefix + ".") { return name }
    return nil
}

/// DER SET OF SecurityInfo (EF.CardAccess/DG14); [] if it doesn't parse.
private func securityInfos(_ data: Data) -> [SecurityInfo] {
    let buf = [UInt8](data)
    guard let outer = derTlv(buf, 0), outer.tag == 0x31 else { return [] }
    let set = Array(outer.value)
    var infos: [SecurityInfo] = []
    var pos = 0
    while pos < set.count {
        guard let seq = derTlv(set, pos), seq.tag == 0x30 else { break }
        let body = Array(seq.value)
        pos = seq.next
        guard let oidTlv = derTlv(body, 0), oidTlv.tag == 0x06 else { continue }
        var info = SecurityInfo()
        info.oidBytes = Data(oidTlv.value)
        info.oid = oidText(oidTlv.value)
        var nums: [Int] = []
        var rpos = oidTlv.next
        while let num = derTlv(body, rpos), num.tag == 0x02 {
            var v = 0; for b in num.value { v = (v << 8) | Int(b) }
            nums.append(v); rpos = num.next
        }
        if nums.count > 0 { info.version = nums[0] }
        if nums.count > 1 { info.param = nums[1] }
        infos.append(info)
    }
    return infos
}

// Data.hex / Data(hex:) already exist (Frame.swift) -- reused here, not reinvented.
private func hexUpper(_ d: Data) -> String { d.hex }

/// ICAO 9303-3 weighted (7,3,1) check digit.
private func checkDigit(_ s: String) -> String {
    let w = [7, 3, 1]
    var total = 0
    for (i, c) in s.enumerated() {
        let v: Int
        if let d = c.wholeNumberValue, c.isNumber { v = d }
        else if c == "<" { v = 0 }
        else if let a = c.asciiValue, a >= 65, a <= 90 { v = Int(a - 65) + 10 }
        else { v = 0 }
        total += v * w[i % 3]
    }
    return String(total % 10)
}
private func checkedSuffix(_ value: String, _ digit: Character) -> String {
    let ok = checkDigit(value) == String(digit) || (digit == "<" && value.allSatisfy { $0 == "<" })
    return ok ? "" : "  (check digit INVALID)"
}

/// ICAO 9303-11 Appendix D.2 MRZ_information string, recomputing all three
/// check digits rather than trusting any pasted in a line.
private func emrtdKmrz(docNumber: String, birth: String, expiry: String) -> String {
    var doc = String(docNumber.uppercased().prefix(9))
    while doc.count < 9 { doc += "<" }
    return doc + checkDigit(doc) + birth + checkDigit(birth) + expiry + checkDigit(expiry)
}

private func isDigits(_ s: String) -> Bool { !s.isEmpty && s.allSatisfy { $0.isNumber } }

private func clean(_ s: String) -> String {
    String(s.map { $0.isASCII && ($0.asciiValue ?? 0) >= 0x20 && ($0.asciiValue ?? 0) < 0x7F ? $0 : "?" })
}
private func row(_ label: String, _ value: String) -> EmrtdRow { EmrtdRow(label: label, value: clean(value)) }

private func personName(_ s0: String) -> String {
    var s = s0
    while s.hasSuffix("<") { s.removeLast() }
    if let r = s.range(of: "<<") {
        let surname = String(s[s.startIndex..<r.lowerBound]).replacingOccurrences(of: "<", with: " ")
        let given = String(s[r.upperBound...]).replacingOccurrences(of: "<", with: " ").trimmingCharacters(in: .whitespaces)
        return given.isEmpty ? surname : "\(surname), \(given)"
    }
    return s.replacingOccurrences(of: "<", with: " ")
}

private func dateText(_ yymmdd: String, birth: Bool) -> String {
    guard yymmdd.count == 6, isDigits(yymmdd), let yy = Int(yymmdd.prefix(2)) else { return yymmdd }
    let thisYear = Calendar(identifier: .gregorian).component(.year, from: Date()) % 100
    let century = birth ? (yy > thisYear ? 1900 : 2000) : (yy < 70 ? 2000 : 1900)
    return "\(century + yy)-\(yymmdd.dropFirst(2).prefix(2))-\(yymmdd.dropFirst(4).prefix(2))"
}

private func mrzRows(_ dg1: Data) -> [EmrtdRow] {
    let mrzData = EmrtdTlv.first(EmrtdTlv.body(dg1), 0x5F1F)
    let mrz = String(decoding: mrzData, as: UTF8.self)
    guard [72, 88, 90].contains(mrz.count) else { return [row("MRZ", "no usable MRZ in DG1")] }
    let chars = Array(mrz)
    func sub(_ c: [Character], _ start: Int, _ len: Int) -> String {
        guard start >= 0, start + len <= c.count, len >= 0 else { return "" }
        return String(c[start..<(start + len)])
    }
    var rows: [EmrtdRow] = []
    let width = mrz.count == 72 ? 36 : mrz.count == 88 ? 44 : 30
    let kind = chars[0]
    rows.append(row("Document type", kind == "P" ? "Passport" : kind == "I" ? "ID card"
                                    : kind == "A" ? "Residence permit" : "Unknown"))
    rows.append(row("Issuing state", sub(chars, 2, 3)))

    var name = "", nationality = "", number = "", numberCd: Character = "<"
    var dob = "", dobCd: Character = "<", sex = "", expiry = "", expiryCd: Character = "<"
    var optional: [String] = []
    if mrz.count == 90 {   // TD1
        name = sub(chars, 60, chars.count - 60); nationality = sub(chars, 45, 3)
        number = sub(chars, 5, 9); numberCd = chars[14]
        dob = sub(chars, 30, 6); dobCd = chars[36]
        sex = sub(chars, 37, 1)
        expiry = sub(chars, 38, 6); expiryCd = chars[44]
        optional = [sub(chars, 15, 15), sub(chars, 48, 11)]
    } else {               // TD2/TD3 share the second-line layout
        let line2 = Array(chars[width...])
        name = sub(chars, 5, width - 5); nationality = sub(line2, 10, 3)
        number = sub(line2, 0, 9); numberCd = line2[9]
        dob = sub(line2, 13, 6); dobCd = line2[19]
        sex = sub(line2, 20, 1)
        expiry = sub(line2, 21, 6); expiryCd = line2[27]
        let optLen = line2.count - 28 - (mrz.count == 88 ? 2 : 1)
        optional = [sub(line2, 28, optLen)]
    }
    rows.append(row("Name", personName(name)))
    rows.append(row("Nationality", nationality))
    rows.append(row("Document number", number.replacingOccurrences(of: "<", with: "") + checkedSuffix(number, numberCd)))
    rows.append(row("Date of birth", dateText(dob, birth: true) + checkedSuffix(dob, dobCd)))
    rows.append(row("Sex", sex == "M" ? "male" : sex == "F" ? "female" : "unspecified"))
    rows.append(row("Date of expiry", dateText(expiry, birth: false) + checkedSuffix(expiry, expiryCd)))
    for o0 in optional {
        let o = o0.replacingOccurrences(of: "<", with: "")
        if !o.isEmpty { rows.append(row("Optional data", o)) }
    }
    return rows
}

private let imageTags: [UInt32: String] = [0x5F16: "Proof of citizenship", 0x5F1D: "Front", 0x5F1E: "Back"]
private let dg11Names: [UInt32: String] = [
    0x5F0E: "Full name", 0x5F0F: "Other name", 0x5F10: "Personal number",
    0x5F11: "Place of birth", 0x5F2B: "Date of birth", 0x5F42: "Address",
    0x5F12: "Telephone", 0x5F13: "Profession", 0x5F14: "Title",
    0x5F15: "Personal summary", 0x5F17: "Other valid TD numbers",
    0x5F18: "Custody information",
]
private let dg12Names: [UInt32: String] = [
    0x5F19: "Issuing authority", 0x5F26: "Date of issue", 0x5F1A: "Other person",
    0x5F1B: "Endorsements", 0x5F1C: "Tax/exit requirements",
    0x5F55: "Personalized at", 0x5F56: "Personalization system",
]

private func dgText(_ tag: UInt32, _ value: Data) -> String {
    var data = value
    if (tag == 0x5F2B || tag == 0x5F26), value.count == 4 { data = Data(hexUpper(value).lowercased().utf8) }
    var text = String(decoding: data, as: UTF8.self)
    if (tag == 0x5F2B || tag == 0x5F26), text.count == 8, isDigits(text) {
        return "\(text.prefix(4))-\(text.dropFirst(4).prefix(2))-\(text.dropFirst(6))"
    }
    if tag == 0x5F0E || tag == 0x5F0F { return personName(text) }
    while text.hasSuffix("<") { text.removeLast() }
    return text.replacingOccurrences(of: "<<", with: ", ").replacingOccurrences(of: "<", with: " ")
}

/// DG11 / DG12. Returns embedded images as [(name, bytes)].
private func detailRows(_ data: Data, _ number: Int) -> ([EmrtdRow], [(String, Data)]) {
    var rows: [EmrtdRow] = []
    var images: [(String, Data)] = []
    let names = number == 11 ? dg11Names : dg12Names
    func walk(_ buf: Data) {
        for it in EmrtdTlv.items(buf) {
            if it.tag == 0xA0 { walk(it.value) }
            else if it.tag == 0x5C || it.tag == 0x02 || it.value.isEmpty { continue }
            else if let name = imageTags[it.tag] {
                images.append((name, it.value))
                rows.append(row(name, "image, \(it.value.count) bytes"))
            } else if let label = names[it.tag] {
                rows.append(row(label, dgText(it.tag, it.value)))
            } else {
                rows.append(row("Tag " + String(it.tag, radix: 16).uppercased(), hexUpper(it.value).lowercased()))
            }
        }
    }
    walk(EmrtdTlv.body(data))
    return (rows, images)
}

private let dgNames: [Int: String] = [
    1: "Details recorded in MRZ", 2: "Encoded Face", 3: "Encoded Finger(s)",
    4: "Encoded Eye(s)", 5: "Displayed Portrait", 6: "Reserved for Future Use",
    7: "Displayed Signature or Usual Mark", 8: "Data Feature(s)",
    9: "Structure Feature(s)", 10: "Substance Feature(s)",
    11: "Additional Personal Detail(s)", 12: "Additional Document Detail(s)",
    13: "Optional Detail(s)", 14: "Security Options",
    15: "Active Authentication Public Key Info", 16: "Person(s) to Notify",
]
private func dgName(_ n: Int) -> String { dgNames[n] ?? "?" }

private func findImage(_ data: Data) -> (ext: String, data: Data)? {
    let magics: [(String, String)] = [("ffd8ff", "jpg"), ("0000000c6a502020", "jp2"), ("ff4fff51", "j2k")]
    for (m, ext) in magics {
        guard let needle = Data(hex: m) else { continue }
        if let r = data.range(of: needle) { return (ext, data[r.lowerBound...]) }
    }
    return nil
}

/// ISO 19794-5 header of the first face; unspecified values are left out.
private func faceRows(_ data: Data) -> [EmrtdRow] {
    var rows: [EmrtdRow] = []
    guard let marker = "FAC\u{0}010\u{0}".data(using: .isoLatin1),
          let mi = data.range(of: marker) else { return rows }
    let b = Array(data[(mi.lowerBound + 14)...])
    guard b.count >= 12 else { return rows }
    func u8(_ i: Int) -> Int { i < b.count ? Int(b[i]) : 0 }
    func be16(_ i: Int) -> Int { i + 1 < b.count ? (u8(i) << 8) | u8(i + 1) : 0 }
    func be24(_ i: Int) -> Int { i + 2 < b.count ? (u8(i) << 16) | (u8(i + 1) << 8) | u8(i + 2) : 0 }
    let points = be16(4)
    let infoAt = 20 + 8 * points
    guard infoAt + 12 <= b.count else { return rows }
    func add(_ label: String, _ names: [Int: String], _ code: Int) { if let v = names[code] { rows.append(row(label, v)) } }
    add("Gender", [1: "male", 2: "female"], u8(6))
    add("Eye colour", [1: "black", 2: "blue", 3: "brown", 4: "grey", 5: "green", 6: "multi-coloured", 7: "pink"], u8(7))
    add("Hair colour", [1: "bald", 2: "black", 3: "blonde", 4: "brown", 5: "grey", 6: "white", 7: "red"], u8(8))
    let mask = be24(9)
    if mask & 1 != 0 {
        let names = ["glasses", "moustache", "beard", "teeth visible", "blink",
                     "mouth open", "left eye patch", "right eye patch",
                     "dark glasses", "distorting medical condition"]
        var set: [String] = []
        for (i, n) in names.enumerated() where (mask >> (i + 1)) & 1 != 0 { set.append(n) }
        rows.append(row("Features", set.isEmpty ? "none" : set.joined(separator: ", ")))
    }
    add("Expression", [1: "neutral", 2: "smile, mouth closed", 3: "smile, mouth open", 4: "raised eyebrows",
                       5: "eyes looking away", 6: "squinting", 7: "frowning"], be16(12))
    func angle(_ code: Int) -> Int? {
        guard code > 0, code <= 180 else { return nil }
        return code <= 91 ? (code - 1) * 2 : (code - 181) * 2
    }
    if b.count > 16 {
        let names = ["yaw", "pitch", "roll"]
        let parts = (0..<3).compactMap { i -> String? in
            guard let a = angle(u8(14 + i)) else { return nil }
            return "\(names[i]) \(a)"
        }
        if !parts.isEmpty { rows.append(row("Pose", parts.joined(separator: ", "))) }
    }
    add("Photo type", [0: "basic", 1: "full frontal", 2: "token frontal"], u8(infoAt))
    add("Capture source", [1: "static photo", 2: "digital still camera", 3: "scanner",
                           4: "video frame", 5: "analogue video", 6: "digital video"], u8(infoAt + 7))
    let device = be16(infoAt + 8)
    if device != 0 { rows.append(row("Capture device", "ID \(String(format: "%04X", device))")) }
    return rows
}

/// ICAO 9303-11 Appendix D.1: SHA1(seed||counter) truncated to 16 bytes,
/// DES-parity-adjusted. counter=1 -> KEnc/KSenc, counter=2 -> KMAC/KSmac.
private func desKey(_ seed16: Data, _ counter: UInt32) -> Data {
    var msg = seed16
    msg.append(contentsOf: withUnsafeBytes(of: counter.bigEndian) { Array($0) })
    let digest = Data(Insecure.SHA1.hash(data: msg)).prefix(16)
    return Data(digest.map { b -> UInt8 in
        let v = b & 0xFE
        return v | (v.nonzeroBitCount % 2 == 0 ? 1 : 0)
    })
}

/// ICAO 9303-11 9.7.1.1: SHA-1 for AES-128, SHA-256 for AES-192/256.
private func paceKdf(_ k: Data, _ counter: UInt32, _ keyLen: Int) -> Data {
    var msg = k
    msg.append(contentsOf: withUnsafeBytes(of: counter.bigEndian) { Array($0) })
    if keyLen == 16 { return Data(Insecure.SHA1.hash(data: msg)).prefix(keyLen) }
    return Data(SHA256.hash(data: msg)).prefix(keyLen)
}
private func pace(_ mrzInfo: String, _ keyLen: Int) -> Data {
    paceKdf(Data(Insecure.SHA1.hash(data: Data(mrzInfo.utf8))), 3, keyLen)
}
private func paceFromCan(_ can: String, _ keyLen: Int) -> Data { paceKdf(Data(can.utf8), 3, keyLen) }

// What the firmware implements: ECDH-GM with AES-CBC-CMAC, keyed by key size.
private let paceSuites: [String: Int] = [
    "0.4.0.127.0.7.2.2.4.2.2": 16, "0.4.0.127.0.7.2.2.4.2.3": 24, "0.4.0.127.0.7.2.2.4.2.4": 32,
]
// NIST P-256, brainpoolP256r1, NIST P-384, brainpoolP384r1 (-1 == "absent", mirrors Python's None).
private let paceParamIds: Set<Int> = [-1, 12, 13, 15, 16]

private let paceOk: UInt8 = 14
private let paceFailureSteps: [UInt8: String] = [
    0: "MSE:Set AT: no reply (desync)",
    1: "MSE:Set AT failed, SW={sw}",
    2: "GA step 1 (nonce request): no reply (desync)",
    3: "GA step 1 failed, SW={sw}",
    4: "GA step 2 (map nonce): no reply (desync)",
    5: "GA step 2 failed, SW={sw}",
    6: "Generic Mapping (G'=[s]G+H) failed -- vanishingly unlikely crypto coincidence, retry",
    7: "GA step 3 (key agreement): no reply (desync)",
    8: "GA step 3 failed, SW={sw}",
    9: "document echoed our own ephemeral public key back (ICAO 9303-11 4.4.3.3 anti-replay check) -- retry",
    10: "round-2 shared secret computation failed -- vanishingly unlikely crypto coincidence, retry",
    11: "GA step 4 (mutual authentication): no reply (desync)",
    12: "GA step 4 failed, SW={sw}",
    13: "mutual authentication token mismatch -- wrong password (check the MRZ fields or CAN), or a transport/desync error",
    15: "cipher suite or curve not supported by this firmware",
]
private let paceGaSwIndex: [UInt8: Int] = [3: 0, 5: 1, 8: 2, 12: 3]

private func paceFailure(_ result: UInt8, mseSw: Data, gaSw: [Data]) -> String {
    var sw: Data? = nil
    if result == 1 { sw = mseSw }
    else if let idx = paceGaSwIndex[result], idx < gaSw.count { sw = gaSw[idx] }
    var step = paceFailureSteps[result] ?? "unknown result code \(result)"
    if let sw { step = step.replacingOccurrences(of: "{sw}", with: hexUpper(sw)) }
    return step
}

private let bacOk: UInt8 = 8
private let bacFailureSteps: [UInt8: String] = [
    0: "SELECT AID: no reply (desync)",
    1: "SELECT AID failed, SW={sw}",
    2: "GET CHALLENGE: no reply (desync)",
    3: "GET CHALLENGE failed, SW={sw}",
    4: "EXTERNAL AUTHENTICATE: no reply (desync)",
    5: "EXTERNAL AUTHENTICATE failed, SW={sw} -- wrong keys (check the MRZ fields), or this document enforces PACE instead of BAC",
    6: "EXTERNAL AUTHENTICATE: M.ICC did not verify against E.ICC -- corrupted reply or wrong keys",
    7: "EXTERNAL AUTHENTICATE: decrypted reply doesn't echo our own RND.IFD -- desync, not a key problem",
]
private func bacFailure(_ result: UInt8, selectAidSw: Data, getChallengeSw: Data, extAuthSw: Data) -> String {
    let sw: Data? = result == 1 ? selectAidSw : result == 3 ? getChallengeSw : result == 5 ? extAuthSw : nil
    var step = bacFailureSteps[result] ?? "unknown result code \(result)"
    if let sw { step = step.replacingOccurrences(of: "{sw}", with: hexUpper(sw)) }
    return step
}

private func emrtdHash(_ alg: String, _ data: Data) -> Data {
    switch alg {
    case "SHA1": return Data(Insecure.SHA1.hash(data: data))
    case "SHA224": return Sha224.hash(data)
    case "SHA256": return Data(SHA256.hash(data: data))
    case "SHA384": return Data(SHA384.hash(data: data))
    case "SHA512": return Data(SHA512.hash(data: data))
    default: return Data()
    }
}

/// Extracts EF.SOD's signed eContent (the LDSSecurityObject bytes) and the
/// first signer certificate's raw DER, by walking CMS SignedData's own
/// DER structure (SEQUENCE/SET/OCTET STRING nesting only) -- mirrors
/// emrtd_sod.py's parse(), minus the signature check itself.
private func emrtdSodParse(_ sod: Data) -> (content: Data, signerCertRaw: Data?)? {
    let outerItems = EmrtdTlv.items(sod)
    guard let outer = outerItems.first else { return nil }
    let cmsBlob = outer.tag == 0x77 ? outer.value : sod
    guard let contentInfo = EmrtdTlv.items(cmsBlob).first else { return nil }
    let ci = EmrtdTlv.items(contentInfo.value)
    guard ci.count >= 2, ci[1].tag == 0xA0 else { return nil }
    guard let signedData = EmrtdTlv.items(ci[1].value).first else { return nil }
    let sd = EmrtdTlv.items(signedData.value)
    guard sd.count >= 3 else { return nil }
    let encap = EmrtdTlv.items(sd[2].value)
    guard encap.count >= 2, encap[1].tag == 0xA0 else { return nil }
    guard let octet = EmrtdTlv.items(encap[1].value).first, octet.tag == 0x04 else { return nil }
    var signerCert: Data? = nil
    for it in sd.dropFirst(3).dropLast() where it.tag == 0xA0 {
        for c in EmrtdTlv.items(it.value) where c.tag == 0x30 { signerCert = c.raw; break }
    }
    return (octet.value, signerCert)
}

private let digestOids: [String: String] = [
    "2b0e03021a": "SHA1", "608648016503040204": "SHA224", "608648016503040201": "SHA256",
    "608648016503040202": "SHA384", "608648016503040203": "SHA512",
]

// MARK: - Reader

@MainActor
public final class EmrtdReader: ObservableObject {
    @Published public private(set) var running = false
    @Published public private(set) var status = ""
    @Published public private(set) var error = ""
    @Published public private(set) var sections: [EmrtdSection] = []

    private var cancelRequested = false
    private var files: [Int: Data] = [:]

    public init() {}

    public func clear() {
        guard !running else { return }
        sections = []; status = ""; error = ""
    }
    public func cancel() { cancelRequested = true; status = "Cancelling" }

    /// Nothing personal stays behind once the screen is left.
    public func discard() {
        cancelRequested = true
        files = [:]
        if !running { clear() }
    }

    public func read(_ client: Client, _ input: EmrtdInput) async {
        guard !running else { return }
        clear(); files = [:]; cancelRequested = false

        var mrzInfo: String? = nil
        let line2 = input.mrzLine2.replacingOccurrences(of: " ", with: "").uppercased()
        if !line2.isEmpty {
            guard line2.count == 44 else {
                error = "MRZ line 2 must be exactly 44 characters (TD3 2nd line), got \(line2.count)."
                return
            }
            let c = Array(line2)
            mrzInfo = emrtdKmrz(docNumber: String(c[0..<9]), birth: String(c[13..<19]), expiry: String(c[21..<27]))
        } else {
            let doc = input.docNumber.trimmingCharacters(in: .whitespaces)
            let birth = input.birth.trimmingCharacters(in: .whitespaces)
            let expiry = input.expiry.trimmingCharacters(in: .whitespaces)
            if !doc.isEmpty || !birth.isEmpty || !expiry.isEmpty {
                guard !doc.isEmpty, birth.count == 6, expiry.count == 6 else {
                    error = "Document number, birth date (YYMMDD) and expiry date (YYMMDD) must all be given together."
                    return
                }
                mrzInfo = emrtdKmrz(docNumber: doc, birth: birth, expiry: expiry)
            }
        }
        let canTrimmed = input.can.trimmingCharacters(in: .whitespaces)
        let can: String? = canTrimmed.isEmpty ? nil : canTrimmed

        running = true
        defer { running = false }
        await info(client, mrzInfo: mrzInfo, can: can, fast: input.fast)
        status = "Done"
    }

    private func checkCancel() throws { if cancelRequested { throw ClientError.badReply } }
    private func addSection(_ title: String, _ rows: [EmrtdRow], image: Data = Data()) {
        sections.append(EmrtdSection(title: title, rows: rows, image: image.isEmpty ? nil : image))
    }

    // MARK: SELECT EF (+ optional prefix APDUs, e.g. an AID select), chunked READ BINARY

    private struct ReadEfResult {
        var atqb = Data(); var found = false
        var prefixSw: Data? = nil; var selectSw: Data? = nil
        var readSw: Data? = nil; var data: Data? = nil; var truncated = false
    }

    private func readEf(_ client: Client, prefix: [Data], fid: UInt16) async -> ReadEfResult {
        var r = ReadEfResult()
        guard let (atqb, responses) = try? await client.hf14b4ReaderApdu(prefix + [selectEf(fid), readBinaryApdu(0, emrtdChunk)]) else { return r }
        r.found = true; r.atqb = atqb
        let n = prefix.count
        if n > 0, responses.count >= n { r.prefixSw = Data(responses[n - 1].suffix(2)) }
        guard responses.count > n else { return r }
        let selSw = Data(responses[n].suffix(2))
        r.selectSw = selSw
        guard selSw == sw9000 else { return r }
        guard responses.count > n + 1 else { return r }
        let chunk0 = responses[n + 1]
        let data0 = chunk0.dropLast(2)
        let readSw = Data(chunk0.suffix(2))
        r.readSw = readSw
        guard (readSw == sw9000 || readSw == Data([0x62, 0x82])), !data0.isEmpty else { return r }
        guard let header = derHeader(Data(data0)) else { r.data = Data(data0); return r }
        let total = header.length + header.headerLen
        if total <= data0.count { r.data = Data(data0.prefix(total)); return r }

        let remaining = total - data0.count
        let nMore = (remaining + emrtdChunk - 1) / emrtdChunk
        let truncatedByCap = nMore > emrtdMaxChunks
        var moreApdus: [Data] = [selectEf(fid)]
        var off = data0.count
        for _ in 0..<min(nMore, emrtdMaxChunks) {
            moreApdus.append(readBinaryApdu(off, min(emrtdChunk, total - off)))
            off += emrtdChunk
        }
        guard let (_, responses2) = try? await client.hf14b4ReaderApdu(prefix + moreApdus),
              responses2.count > n, Data(responses2[n].suffix(2)) == sw9000 else {
            r.data = Data(data0); r.truncated = true; return r
        }
        var acc = Data(data0)
        var truncated = truncatedByCap
        for resp in responses2[(n + 1)...] {
            if Data(resp.suffix(2)) != sw9000 { truncated = true; break }
            acc += resp.dropLast(2)
        }
        r.data = acc.prefix(total)
        r.truncated = truncated || acc.count < total
        return r
    }

    // MARK: Secure-messaging file reads (post-PACE)

    private func smRead(_ client: Client, fid: UInt16, off: Int, len: Int) async throws -> Data {
        let r = try await client.hf14b4EmrtdSm(op: 2, fileId: fid, offset: UInt16(off), length: UInt16(len))
        guard r.ok, r.sw == 0x9000 else {
            throw EmrtdReadError.problem("SW=\(String(format: "%04X", r.sw))" + (r.ok ? "" : " (no reply or bad MAC)"))
        }
        guard !r.data.isEmpty else { throw EmrtdReadError.problem("empty reply") }
        return r.data
    }

    private func smReadFile(_ client: Client, fid: UInt16, progress: Bool = false) async throws -> Data {
        var data = try await smRead(client, fid: fid, off: 0, len: emrtdSmHead)
        guard let header = derHeader(data) else { throw EmrtdReadError.problem("not a DER file") }
        let total = header.length + header.headerLen
        guard total <= 0x8000 else { throw EmrtdReadError.problem("\(total) bytes, over the 32K READ BINARY limit") }
        while data.count < total {
            try checkCancel()
            if progress { status = "Reading: \(data.count)/\(total) bytes" }
            data += try await smRead(client, fid: fid, off: data.count, len: min(emrtdSmChunk, total - data.count))
        }
        return data.prefix(total)
    }

    // MARK: Main flow, mirrors cli_hf_emrtd.py's HF14BEmrtdInfo._info()

    private func info(_ client: Client, mrzInfo: String?, can: String?, fast: Bool) async {
        status = "Looking for the chip"
        let pace = await readEf(client, prefix: [], fid: efCardAccess)
        guard pace.found else { error = "No ISO14443-4 tag found (14A or 14B)"; return }

        var rows: [EmrtdRow] = [row("Interface", pace.atqb.isEmpty ? "ISO14443-A" : "ISO14443-B")]
        var paceInfos: [SecurityInfo]? = nil

        if pace.selectSw == nil {
            rows.append(row("EF_CardAccess", "SELECT got no reply (desync)"))
            addSection("EF_CardAccess (PACE)", rows)
            error = "SELECT EF_CardAccess got no reply"
            return
        } else if pace.data == nil, pace.readSw == nil, pace.selectSw == sw9000 {
            rows.append(row("EF_CardAccess", "READ BINARY got no reply (desync)"))
            addSection("EF_CardAccess (PACE)", rows)
            error = "READ BINARY got no reply"
            return
        } else if pace.selectSw != sw9000 {
            rows.append(row("PACE", "not present (SW=\(hexUpper(pace.selectSw!))) -- PACE not offered, this document is BAC-only"))
        } else if pace.data == nil {
            rows.append(row("PACE", "present but unreadable (SW=\(hexUpper(pace.readSw ?? Data())))"))
        } else {
            let infos = securityInfos(pace.data!)
            if infos.isEmpty {
                rows.append(row("PACE", "present but could not be parsed as SecurityInfos (\(pace.data!.count) bytes)"))
            } else {
                paceInfos = infos
                for i in infos {
                    let label = classifyOid(i.oid) ?? "unrecognized protocol"
                    var v = "OID \(i.oid)"
                    if i.version >= 0 { v += "  version \(i.version)" }
                    if i.param >= 0 { v += "  param \(i.param)" }
                    rows.append(row(label, v))
                }
            }
            if pace.truncated { rows.append(row("Note", "only \(pace.data!.count) bytes of the file could be read")) }
        }
        addSection("EF_CardAccess (PACE)", rows)

        // An incomplete EF.CardAccess may hide a PACE offer: don't go on to BAC.
        if paceInfos == nil, pace.data != nil, pace.truncated { return }

        let offered = (paceInfos ?? []).filter { classifyOid($0.oid) == "PACE" }
        let haveCreds = mrzInfo != nil || can != nil

        // PACE runs from the MF: don't probe EF.COM under the LDS1 app first.
        if !(!offered.isEmpty && haveCreds) {
            await probeComUnauthenticated(client)
        }
        guard haveCreds else { return }

        if !offered.isEmpty {
            await runPace(client, offered: offered, mrzInfo: mrzInfo, can: can, fast: fast)
            return
        }
        guard let mrzInfo else {
            error = "No PACE in EF.CardAccess, and the CAN alone has no BAC equivalent -- give the MRZ fields for BAC."
            return
        }
        await runBac(client, mrzInfo: mrzInfo)
    }

    private func probeComUnauthenticated(_ client: Client) async {
        let com = await readEf(client, prefix: [selectAidMrtd], fid: efCom)
        var rows: [EmrtdRow] = []
        if !com.found {
            rows.append(row("EF_COM", "tag lost between the two probes -- retry"))
        } else if com.prefixSw == nil {
            rows.append(row("SELECT AID", "no reply (desync)"))
        } else if com.prefixSw != sw9000 {
            rows.append(row("SELECT AID", "failed (SW=\(hexUpper(com.prefixSw!))) -- not an ISO14443-4 eMRTD application"))
        } else if com.selectSw == nil {
            rows.append(row("SELECT EF_COM", "no reply (desync)"))
        } else if com.selectSw != sw9000 {
            rows.append(row("EF_COM", "access-protected at SELECT EF (SW=\(hexUpper(com.selectSw!))) -- BAC/PACE required before reading data groups, as expected"))
        } else if com.readSw == nil {
            rows.append(row("READ BINARY", "no reply (desync)"))
        } else if com.readSw != sw9000, com.data == nil {
            rows.append(row("EF_COM", "access-protected (SW=\(hexUpper(com.readSw!))) -- BAC/PACE required before reading data groups, as expected"))
        } else if let data = com.data, !data.isEmpty {
            rows.append(row("EF_COM", "readable without authentication (\(data.count) bytes) -- unusual for a real ePassport"))
            rows.append(row("Data", hexUpper(data)))
        } else {
            rows.append(row("EF_COM", "SELECT ok but READ BINARY returned nothing (SW=\(hexUpper(com.readSw ?? Data())))"))
        }
        addSection("EF_COM (under the LDS1 application)", rows)
    }

    private func runPace(_ client: Client, offered: [SecurityInfo], mrzInfo: String?, can: String?, fast: Bool) async {
        guard let paceInfo = offered.first(where: { paceSuites[$0.oid] != nil && paceParamIds.contains($0.param) }) else {
            error = "PACE offered, but only ECDH-GM-AES on NIST P-256/P-384 and brainpoolP256r1/P384r1 is implemented."
            return
        }
        let keyLen = paceSuites[paceInfo.oid]!
        let kpi: Data; let passwordRef: UInt8
        if let mrzInfo { kpi = pace(mrzInfo, keyLen); passwordRef = 1 }
        else { kpi = paceFromCan(can!, keyLen); passwordRef = 2 }

        status = paceInfo.param == 15 || paceInfo.param == 16 ? "PACE, 384-bit curve, takes several seconds" : "PACE"
        guard let result = try? await client.hf14b4EmrtdPace(
            kpi: kpi, oid: paceInfo.oidBytes, passwordRef: passwordRef,
            hasParam: paceInfo.param >= 0, paramId: UInt8(max(paceInfo.param, 0)), keep: true) else {
            error = "device call failed"
            return
        }
        guard result.result == paceOk else {
            error = "PACE failed at " + paceFailure(result.result, mseSw: result.mseSetAtSw, gaSw: result.gaSw)
            return
        }
        addSection("PACE authentication", [row("Status", "authenticated")])
        do {
            try await dumpDocument(client, fast: fast)
        } catch let e as EmrtdReadError {
            if case let .problem(m) = e { error = "read failed: \(m)" }
        } catch {
            self.error = "read failed: \(error.localizedDescription)"
        }
        _ = try? await client.hf14b4EmrtdSm(op: 0)
    }

    private func runBac(_ client: Client, mrzInfo: String) async {
        let kseed = Data(Insecure.SHA1.hash(data: Data(mrzInfo.utf8))).prefix(16)
        let kenc = desKey(Data(kseed), 1), kmac = desKey(Data(kseed), 2)
        let rndIfd = Data((0..<8).map { _ in UInt8.random(in: 0...255) })
        let kIfd = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        guard let p = try? await client.hf14b4EmrtdBac(kenc: kenc, kmac: kmac, rndIfd: rndIfd, kIfd: kIfd) else {
            error = "device call failed"
            return
        }
        guard p.result == bacOk else {
            error = "BAC failed at " + bacFailure(p.result, selectAidSw: p.selectAidSw, getChallengeSw: p.getChallengeSw, extAuthSw: p.extAuthSw)
            return
        }
        let kseedSession = Data(zip(kIfd, p.kIcc).map { $0 ^ $1 })
        let ksEnc = desKey(kseedSession, 1), ksMac = desKey(kseedSession, 2)
        let ssc = p.rndIc.suffix(4) + rndIfd.suffix(4)
        addSection("BAC authentication", [
            row("Status", "authenticated"),
            row("KSenc", hexUpper(ksEnc)), row("KSmac", hexUpper(ksMac)), row("SSC", hexUpper(ssc)),
            row("Note", "session keys only -- secure messaging for BAC (3DES) is not implemented"),
        ])
    }

    private func dumpDocument(_ client: Client, fast: Bool) async throws {
        let r = try await client.hf14b4EmrtdSm(op: 1)   // secure SELECT AID (the eMRTD application)
        guard r.ok, r.sw == 0x9000 else {
            throw EmrtdReadError.problem("secure SELECT AID failed" + (r.sw != 0 ? " SW=\(String(format: "%04X", r.sw))" : ""))
        }
        let com = try await smReadFile(client, fid: efCom)
        let dgTags: [UInt8: Int] = [0x61: 1, 0x75: 2, 0x63: 3, 0x76: 4, 0x65: 5, 0x66: 6, 0x67: 7,
                                    0x68: 8, 0x69: 9, 0x6A: 10, 0x6B: 11, 0x6C: 12, 0x6D: 13,
                                    0x6E: 14, 0x6F: 15, 0x70: 16]
        let list = EmrtdTlv.first(EmrtdTlv.body(com), 0x5C)
        var dgs: [Int] = []
        for b in list { if let n = dgTags[b], !dgs.contains(n) { dgs.append(n) } }
        dgs.sort()
        addSection("EF_COM", dgs.map { row("EF_DG\($0)", dgName($0)) })

        let sod = try await smReadFile(client, fid: efSod)

        for n in dgs {
            try checkCancel()
            let title = "EF_DG\(n)  \(dgName(n))"
            let eac = n == 3 || n == 4
            let slow = n == 2 || n == 5 || n == 7
            if eac {
                addSection(title, [row("Status", "not read, needs Terminal Authentication (EAC)")])
                continue
            }
            if fast, slow {
                addSection(title, [row("Status", "skipped (--fast)")])
                continue
            }
            let data = try await smReadFile(client, fid: 0x0100 + UInt16(n), progress: slow)
            files[n] = data
            showDg(n, data)
        }
        report(sod)
    }

    private func showDg(_ number: Int, _ data: Data) {
        let title = "EF_DG\(number)  \(dgName(number))"
        var rows: [EmrtdRow] = []
        var image = Data()
        if number == 1 {
            rows = mrzRows(data)
        } else if number == 2 || number == 5 || number == 7 {
            if let found = findImage(data) {
                image = found.data
                rows.append(row("Image", "\(found.ext == "jpg" ? "JPEG" : "JPEG 2000"), \(found.data.count) bytes"))
            } else {
                rows.append(row("Image", "no image header found"))
            }
            if number == 2 { rows.append(contentsOf: faceRows(data)) }
        } else if number == 11 || number == 12 {
            let (r, _) = detailRows(data, number)
            rows = r
        } else if number == 14 {
            for i in securityInfos(EmrtdTlv.body(data)) {
                let label = classifyOid(i.oid) ?? "unrecognized protocol"
                rows.append(row(label, "OID \(i.oid)" + (i.version >= 0 ? "  version \(i.version)" : "")))
            }
        } else {
            rows.append(row("Size", "\(data.count) bytes"))
        }
        addSection(title, rows, image: image)
    }

    private func report(_ sod: Data) {
        var rows: [EmrtdRow] = []
        guard let parsed = emrtdSodParse(sod) else {
            rows.append(row("Hashes", "could not parse the hash list"))
            addSection("EF_SOD  Document Security Object", rows)
            return
        }
        let seq = EmrtdTlv.items(EmrtdTlv.body(parsed.content))
        let parts = seq.filter { $0.tag == 0x30 }
        if parts.count >= 2, let algName = digestOids[hexUpper(EmrtdTlv.first(parts[0].value, 0x06)).lowercased()] {
            rows.append(row("Hash algorithm", algName))
            var listed: [Int] = []
            for e in EmrtdTlv.items(parts[1].value) {
                let num = EmrtdTlv.first(e.value, 0x02)
                guard !num.isEmpty else { continue }
                let n = Int(num[num.index(num.endIndex, offsetBy: -1)])
                listed.append(n)
                if let fileData = files[n] {
                    let want = EmrtdTlv.first(e.value, 0x04)
                    rows.append(row("EF_DG\(n)", emrtdHash(algName, fileData) == want ? "hash OK" : "hash MISMATCH"))
                } else {
                    rows.append(row("EF_DG\(n)", "not read"))
                }
            }
            for n in files.keys.sorted() where !listed.contains(n) {
                rows.append(row("EF_DG\(n)", "no hash in SOD"))
            }
        } else {
            rows.append(row("Hashes", "could not parse the hash list"))
        }
        rows.append(row("SOD signature", "not checked (needs a ported RSA/ECDSA verifier, see the app's open items)"))
        if let certRaw = parsed.signerCertRaw, let info = emrtdCertificateInfo(certRaw) {
            rows.append(row("Signer", info.subject))
            rows.append(row("Issued by", info.issuer))
            rows.append(row("Valid", "\(info.notBefore) to \(info.notAfter)"))
        }
        addSection("EF_SOD  Document Security Object", rows)
    }
}

public enum EmrtdReadError: Error, LocalizedError {
    case problem(String)
    public var errorDescription: String? { if case let .problem(m) = self { return m }; return nil }
}

// MARK: - Minimal X.509 field extraction (subject/issuer/validity only, no
// signature math -- see emrtd_sod.py's certificate()).

private let nameAttrs: [String: String] = [
    "2.5.4.3": "CN", "2.5.4.5": "serialNumber", "2.5.4.6": "C", "2.5.4.10": "O", "2.5.4.11": "OU",
]
private func x509Name(_ value: Data) -> String {
    var parts: [String] = []
    for rdn in EmrtdTlv.items(value) {
        for attr in EmrtdTlv.items(rdn.value) {
            let kv = EmrtdTlv.items(attr.value)
            guard kv.count >= 2, kv[0].tag == 0x06 else { continue }
            guard let label = nameAttrs[oidText(Array(kv[0].value)[...])] else { continue }
            let text = kv[1].value.first == 0x1E
                ? (String(data: kv[1].value, encoding: .utf16BigEndian) ?? "")
                : String(decoding: kv[1].value, as: UTF8.self)
            parts.append("\(label)=\(text)")
        }
    }
    return parts.joined(separator: ", ")
}
private func x509Time(_ item: EmrtdTlv.Item) -> String {
    var text = String(decoding: item.value, as: UTF8.self)
    if item.tag == 0x17 {   // UTCTime, RFC 5280 century rule
        text = (text.prefix(2) >= "50" ? "19" : "20") + text
    }
    guard text.count >= 8 else { return text }
    return "\(text.prefix(4))-\(text.dropFirst(4).prefix(2))-\(text.dropFirst(6).prefix(2))"
}
private struct EmrtdCertInfo { let subject, issuer, notBefore, notAfter: String }
private func emrtdCertificateInfo(_ raw: Data) -> EmrtdCertInfo? {
    guard let cert = EmrtdTlv.items(raw).first else { return nil }
    let seq = EmrtdTlv.items(cert.value)
    guard let tbs = seq.first else { return nil }
    var fields = EmrtdTlv.items(tbs.value)
    if fields.first?.tag == 0xA0 { fields.removeFirst() }
    guard fields.count >= 6 else { return nil }
    let issuer = fields[2], validity = fields[3], subject = fields[4]
    let v = EmrtdTlv.items(validity.value)
    guard v.count >= 2 else { return nil }
    return EmrtdCertInfo(subject: x509Name(subject.value), issuer: x509Name(issuer.value),
                          notBefore: x509Time(v[0]), notAfter: x509Time(v[1]))
}
