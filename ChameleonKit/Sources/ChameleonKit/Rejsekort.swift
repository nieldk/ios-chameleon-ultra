import Foundation

// MARK: - Rejsekort (Danish travel card) decoder.
//
// Direct port of the Sailfish app's qml/pages/RejsekortPage.qml, which itself
// reverse-engineered the on-card layout from the operator's decompiled Android
// app bytecode (see that file's own comments: "Java x(sector, true)", "Java
// d(bArr, offset, len)", etc.). Every bit offset, magic number, sector/key,
// and epoch constant below is copied as-is from that source, including two
// spots that look like inconsistencies but are reproduced deliberately:
//   - keyForSector(13) returns "722bfcc5375f", even though buildQueue()'s own
//     comment for the sector-13 read says key "0297927c0f77" -- the comment
//     is stale; the function actually used by the app is keyForSector().
//   - dateFromCompact() (used only for TCEL journey-event dates) builds its
//     epoch from the device's LOCAL timezone (`new Date(1997,0,1)`), while
//     the TCCI-expiry and TCST-timestamp code paths each use their own fixed
//     UTC-ms epoch constant instead of calling it. That's how the original
//     computes it; unifying them would silently change the displayed dates
//     on a non-CET device.
//
// Only the sectors buildQueue() actually queues are ever populated, so the
// extended TCCP sector scan and the TCST (sectors 36-38) parsing below are
// mostly dead code in practice -- they're kept anyway because sector 13
// block 0 (which IS read) is the first entry of the TCCP scan list, so it
// does run, and because matching the original byte-for-byte is safer than
// guessing which branches are reachable.

public struct RejsekortEvent {
    public var date = "", time = "", action = ""
    public var location = 0, charge = 0, operatorAID = 0
}

public struct RejsekortTrip {
    public var priceStr = "", action = ""
    public var operatorAID = 0
    public var ciDate = "", ciTime = "", coDate = "", coTime = ""
    public var ciLoc = 0, coLoc = 0
}

public struct RejsekortCard {
    public var cardNumber = ""
    public var balance = ""
    public var expiry = ""
    public var cardStatus = ""
    public var trips: [RejsekortTrip] = []
}

/// (sector, block) pairs read before decoding, matching buildQueue() exactly:
/// TCEL (sectors 3-7, blocks 0-2), TCCI (0,1), TCPU balance (9,2), TCCP (13,0).
public let rejsekortReadPlan: [(sector: Int, block: Int)] = {
    var plan: [(Int, Int)] = []
    for s in 3...7 { for b in 0...2 { plan.append((s, b)) } }
    plan.append((0, 1))
    plan.append((9, 2))
    plan.append((13, 0))
    return plan
}()

/// Sector Key A -- single key for all sectors (per Proxmark3 mfc_default_keys.dic).
public func rejsekortKeyForSector(_ s: Int) -> Data {
    if s < 8 || s == 39 { return Data(hex: "fc00018778f7")! }
    if s < 13 { return Data(hex: "0297927c0f77")! }
    return Data(hex: "722bfcc5375f")!
}

public func rejsekortOperatorName(_ aid: Int) -> String {
    let ops: [Int: String] = [
        2001: "Movia N", 2002: "DSB", 2003: "Metro",
        2004: "Sydtrafik", 2005: "Nordjyllands Trafikselskab",
        2006: "Movia", 2007: "Midttrafik", 2008: "Fynbus",
        2009: "BAT", 2010: "Lokalbanerne", 2011: "Arriva",
        2012: "Vestsjællands Lokaltrafik", 2013: "DSB",
        2014: "Movia S", 2015: "Movia V",
    ]
    return ops[aid] ?? ""
}

public func rejsekortLocationName(_ loc: Int) -> String {
    guard loc != 0 else { return "" }
    return rejsekortFarePoints[loc] ?? "Loc \(loc)"
}

// MARK: - Bit-level helpers (exact port)

/// Java x(sector, true) bit-reverses each byte before parsing; after
/// reversal, Java d(bArr,offset,len) effectively reads bits LSB-first from
/// the original bytes.
private func rkBitRevByte(_ b: UInt8) -> UInt8 {
    var b = b
    b = ((b & 0xAA) >> 1) | ((b & 0x55) << 1)
    b = ((b & 0xCC) >> 2) | ((b & 0x33) << 2)
    return ((b & 0xF0) >> 4) | ((b & 0x0F) << 4)
}

private func rkHexToBits(_ hex: String) -> [UInt8] {
    var bits: [UInt8] = []
    let chars = Array(hex)
    var i = 0
    while i + 1 < chars.count {
        guard let byte = UInt8(String(chars[i...i + 1]), radix: 16) else { break }
        let b = rkBitRevByte(byte)
        for j in stride(from: 7, through: 0, by: -1) { bits.append((b >> j) & 1) }
        i += 2
    }
    return bits
}

/// Assembles an integer LSB-first from bits, matching Java d(bArr, offset, len).
/// The first bit (at `start`) is the least significant bit of the result.
/// Out-of-range bits (shorter block than expected) read as 0, matching JS's
/// `bits[i] === "1"` being false for an out-of-bounds string index.
private func rkFieldInt(_ bits: [UInt8], _ start: Int, _ len: Int) -> Int {
    var result = 0
    for i in 0..<len {
        let idx = start + i
        if idx >= 0, idx < bits.count, bits[idx] == 1 { result |= (1 << i) }
    }
    return result
}

/// Plain MSB-first binary read (`parseInt(bitstring, 2)`), used only for
/// TCST's leading `tid` field -- unlike every other field in this file, that
/// one line reads the bit-string directly rather than through fieldInt().
private func rkFieldIntMSB(_ bits: [UInt8], _ start: Int, _ len: Int) -> Int {
    var result = 0
    for i in 0..<len {
        let idx = start + i
        result <<= 1
        if idx >= 0, idx < bits.count, bits[idx] == 1 { result |= 1 }
    }
    return result
}

// MARK: - Date/time formatting (local calendar, matching JS Date field accessors)

private let rkCalendar: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = .current
    return c
}()

private func rkYMD(_ date: Date) -> String {
    let c = rkCalendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
}

private func rkHM(_ date: Date) -> String {
    let c = rkCalendar.dateComponents([.hour, .minute], from: date)
    return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
}

/// dateFromCompact(days): epoch is LOCAL midnight 1997-01-01 (matches JS
/// `new Date(1997, 0, 1)`, which is local-time, not UTC) -- only used for
/// TCEL journey-event dates, unlike the two fixed-UTC-ms epochs below.
private func rkDateFromCompactLocal(_ days: Int) -> String {
    let epoch = rkCalendar.date(from: DateComponents(year: 1997, month: 1, day: 1)) ?? Date(timeIntervalSince1970: 0)
    return rkYMD(epoch.addingTimeInterval(Double(days) * 86400))
}

private func rkToMins(_ dateStr: String, _ timeStr: String) -> Double {
    guard !dateStr.isEmpty, !timeStr.isEmpty else { return 0 }
    let dp = dateStr.split(separator: "-").compactMap { Int($0) }
    let tp = timeStr.split(separator: ":").compactMap { Int($0) }
    guard dp.count == 3, tp.count == 2 else { return 0 }
    var comps = DateComponents()
    comps.year = dp[0]; comps.month = dp[1]; comps.day = dp[2]
    comps.hour = tp[0]; comps.minute = tp[1]
    guard let d = rkCalendar.date(from: comps) else { return 0 }
    return (d.timeIntervalSince1970 / 60).rounded()
}

// MARK: - Top-level decode

/// `blocks[sector*100 + block]` = that block's hex string (uppercase or
/// lowercase, either works), for exactly the (sector, block) pairs in
/// `rejsekortReadPlan` that were successfully read. Missing/failed reads are
/// simply absent, matching the original's "skip failed block, keep going".
public func decodeRejsekort(_ blocks: [Int: String], uid: String = "") -> RejsekortCard {
    func getBlock(_ sector: Int, _ block: Int) -> String { blocks[sector * 100 + block] ?? "" }

    var card = RejsekortCard()
    // cardNumber starts as the raw UID (matches onHf14aScanResult's
    // `page.cardNumber = uid` fallback); a successful TCCP block parse below
    // overwrites it with the printed, Luhn-checked card number.
    card.cardNumber = uid

    // TCCI — sector 0 block 1. CardValidityEndDate (14 bits @34, DateCompact,
    // days since 1997-01-01) and status code (8 bits @48).
    let tcci = getBlock(0, 1)
    if tcci.count >= 32 {
        let tbits = rkHexToBits(tcci)
        let expDays = rkFieldInt(tbits, 34, 14)
        if expDays > 0 {
            // epoch + (days+1) days - 1s = end of day(days); f1804a CET epoch.
            let expDate = Date(timeIntervalSince1970: 852073200 + Double(expDays + 1) * 86400 - 1)
            card.expiry = rkYMD(expDate)
            let dateExpired = expDate <= Date()
            if dateExpired {
                card.cardStatus = "✗ Expired"
            } else {
                let statusVal8 = rkFieldInt(tbits, 48, 8)
                let labels: [Int: String] = [
                    1: "✓ Enabled", 37: "✓ Enabled (conditional)", 33: "✓ Valid",
                    63: "⚠ Suspended", 88: "✗ Expired",
                ]
                card.cardStatus = labels[statusVal8] ?? "Status \(statusVal8)"
            }
        }
    }

    // TCCP (simple format) — sector 13 block 0: card serial = 34-bit value
    // at bit offset 34. Card number = "308430" + serial.zfill(9) + Luhn digit.
    let tccpSimple = getBlock(13, 0)
    if tccpSimple.count >= 32 {
        let tcbits = rkHexToBits(tccpSimple)
        let serial = rkFieldInt(tcbits, 34, 34)
        var serialStr = String(serial)
        while serialStr.count < 9 { serialStr = "0" + serialStr }
        let rawNo = "308430" + serialStr
        card.cardNumber = formatCardNumber(rawNo: rawNo)
    }

    // TCPU v6 dynamic block = sector 9 block 2 (32 bytes as 2x16): purseValue
    // 23-bit magnitude @16, sign bit @39.
    let bDyn2 = getBlock(9, 2)
    if bDyn2.count >= 32 {
        let pbits = rkHexToBits(bDyn2)
        let mag = rkFieldInt(pbits, 16, 23)
        let sign = rkFieldInt(pbits, 39, 1) == 1
        let bal = sign ? -((1 << 23) - mag) : mag
        if abs(bal) < 200_000 {
            let bkr = abs(bal) / 100
            let boe = abs(bal) % 100
            card.balance = "\(bal < 0 ? "-" : "")\(bkr),\(String(format: "%02d", boe)) kr"
        }
    }

    // TCEL journey events — sectors 3-7, blocks 0-2 (3 events/sector x 5 sectors).
    var events: [RejsekortEvent] = []
    for sec in 3...7 {
        for blk in 0...2 {
            let evh = getBlock(sec, blk)
            guard evh.count >= 32 else { continue }
            let ev = rkHexToBits(evh)
            let date = rkFieldInt(ev, 8, 14)
            guard date != 0 else { continue }
            let v4raw = rkFieldInt(ev, 22, 5)
            let mins = rkFieldInt(ev, 27, 6)
            let hrs = rkFieldInt(ev, 33, 5)
            _ = v4raw * 2   // secs, matches original: computed but unused downstream
            let evtRaw = rkFieldInt(ev, 83, 6)
            let loc = rkFieldInt(ev, 51, 14)
            let charge = rkFieldInt(ev, 94, 20)
            let action: String
            switch evtRaw {
            case 27: action = "🟢 Check-in"
            case 28: action = "🏁 Check-out"
            case 29: action = "🔵 Control"
            case 8, 31, 55: action = "💳 Top-up"
            case 22, 0, 25: continue   // INITIATION / EMPTY / unknown type 25
            default: action = "Event \(evtRaw)"
            }
            let aid = rkFieldInt(ev, 39, 12)
            events.append(RejsekortEvent(date: rkDateFromCompactLocal(date),
                                          time: String(format: "%02d:%02d", hrs, mins),
                                          action: action, location: loc, charge: charge, operatorAID: aid))
        }
    }

    if let mostRecent = events.max(by: { ($0.date + $0.time) < ($1.date + $1.time) }),
       mostRecent.action.contains("Check-in") {
        card.cardStatus = "🚌 Currently checked in — " + card.cardStatus
    }

    events.sort { ($0.date + $0.time) > ($1.date + $1.time) }
    // 0x0f "🚌 Transit" events never occur given the action mapping above
    // (there's no case that produces that literal string), so the
    // alternating check-in/check-out relabel pass in the original is a
    // no-op here too -- preserved as a comment rather than dead code.

    // TCCP (extended multi-sector scan) — only sector 13 block 0 of this
    // list was ever actually read; every other sector/other half-block in
    // it is always empty, so this only ever (re-)derives the card number
    // from the same sector-13 data the simple path above already used, via
    // a different bit layout, when that block's first byte is 0xA2.
    let tccpSectors: [(Int, Int)] = [(13, 0), (13, 1), (14, 0), (14, 1), (15, 0), (15, 1),
                                      (16, 0), (16, 1), (8, 0), (8, 1), (10, 0), (10, 1), (9, 0), (11, 0)]
    for (s, b) in tccpSectors {
        let block = getBlock(s, b)
        guard block.count >= 32, let firstByte = UInt8(block.prefix(2), radix: 16), firstByte == 0xA2 else { continue }
        let nextBlock = getBlock(s, b + 1)
        let combined = block + (nextBlock.isEmpty ? String(repeating: "0", count: 32) : nextBlock)
        if combined.count >= 32 {
            let tcbits = rkHexToBits(combined)
            let cnLow = rkFieldInt(tcbits, 34, 20)
            let cnHigh = rkFieldInt(tcbits, 54, 14)
            let cnum = cnHigh * 1_048_576 + cnLow
            if cnum > 0 {
                var cn = String(cnum)
                while cn.count < 10 { cn = "0" + cn }
                if cn.count > 10 { cn = String(cn.suffix(10)) }   // zero-pad-then-slice(-10), matches original
                let cArr = Array(cn)
                let main = "30843\(cArr[0]) \(String(cArr[1...3])) \(String(cArr[4...6])) \(String(cArr[7...9]))"
                card.cardNumber = luhnFormatAlt(main)
            }
        }
        break
    }

    // TCST journey records — sectors 36-38 (never queued by rejsekortReadPlan,
    // so these always come back empty and this loop is always a no-op in
    // practice; kept for byte-for-byte parity with the original, in case the
    // read plan is ever extended to cover them).
    var journeyTrips: [(date: String, time: String, location: Int, dstDate: String, dstTime: String,
                         dstLocation: Int, value: Int, coComplete: Bool, startMins: Int)] = []
    let tcstSets: [[(Int, Int)]] = [
        [(36, 0), (36, 1), (36, 2)], [(36, 6), (36, 7), (36, 8)], [(36, 12), (36, 13), (36, 14)],
        [(37, 3), (37, 4), (37, 5)], [(37, 9), (37, 10), (37, 11)],
        [(38, 0), (38, 1), (38, 2)], [(38, 6), (38, 7), (38, 8)],
    ]
    let tcstEpoch = 946681200.0   // f1805b = 2000-01-01T00:00:00 CET
    for g in tcstSets {
        let h0 = getBlock(g[0].0, g[0].1), h1 = getBlock(g[1].0, g[1].1), h2 = getBlock(g[2].0, g[2].1)
        guard !h0.isEmpty, !h1.isEmpty, !h2.isEmpty, h0.count >= 32 else { continue }
        let tb = rkHexToBits(h0 + h1 + h2)
        // tid uses parseInt(bitstring, 2), i.e. plain MSB-first binary --
        // NOT the LSB-first assembly fieldInt()/rkFieldInt use everywhere
        // else in this file. Only its zero/nonzero-ness is checked below, but
        // this is kept bit-exact rather than reusing rkFieldInt here.
        let tid = rkFieldIntMSB(tb, 0, 8)
        guard tid != 0 else { continue }
        var tver = rkFieldInt(tb, 8, 6)
        guard tver >= 1 else { continue }
        if tver > 5 { tver = 5 }
        let hBit = rkFieldInt(tb, 41, 1) == 1
        let eBit = rkFieldInt(tb, 38, 1) == 1
        let lOff = hBit ? 87 : 44, mOff = hBit ? 89 : 46, vOff = hBit ? 152 : 109
        let xOff = hBit ? 181 : 138, yOff = hBit ? 195 : 152
        let valModel = rkFieldInt(tb, lOff, 2)
        let valStatus = rkFieldInt(tb, mOff, 2)
        let coComplete = eBit && valModel == 1 && valStatus == 2
        let tval = rkFieldInt(tb, vOff, 17)
        guard tval <= 50000 else { continue }
        let tloc = rkFieldInt(tb, xOff, 14)
        let tmins = rkFieldInt(tb, yOff, 24)
        guard tmins != 0 else { continue }
        let dstPlaceOff = hBit ? (eBit ? 267 : 231) : (eBit ? 224 : 188)
        let dstTimeOff = hBit ? (eBit ? 343 : 281) : (eBit ? 300 : 238)
        let dstLoc = coComplete ? rkFieldInt(tb, dstPlaceOff, 14) : 0
        let dstMins = coComplete ? rkFieldInt(tb, dstTimeOff, 24) : 0
        let tdt = Date(timeIntervalSince1970: tcstEpoch + Double(tmins) * 60)
        var ddate = "", dtime = ""
        if dstMins > 0 {
            let ddt = Date(timeIntervalSince1970: tcstEpoch + Double(dstMins) * 60)
            ddate = rkYMD(ddt); dtime = rkHM(ddt)
        }
        journeyTrips.append((rkYMD(tdt), rkHM(tdt), tloc, ddate, dtime, dstLoc, tval, coComplete, tmins))
    }
    // Dedupe: if two trips share startMins, keep the one with coComplete=true.
    journeyTrips = journeyTrips.enumerated().filter { di, t in
        !journeyTrips.enumerated().contains { dj, t2 in
            di != dj && t.startMins == t2.startMins &&
            ((!t.coComplete && t2.coComplete) || (!t.coComplete && !t2.coComplete && di > dj))
        }
    }.map(\.element)

    journeyTrips.sort { ($0.date + $0.time) > ($1.date + $1.time) }
    events.sort { ($0.date + $0.time) > ($1.date + $1.time) }

    var paired: [RejsekortTrip] = []
    var usedEvents = Set<Int>()
    for trip in journeyTrips {
        let tkr = abs(trip.value) / 100, toe = abs(trip.value) % 100
        let priceStr = "\(tkr),\(String(format: "%02d", toe)) kr"
        let tripMins = rkToMins(trip.date, trip.time)

        var bestDiff = Double.greatestFiniteMagnitude, bestCiIdx = -1
        for (ei, ev) in events.enumerated() {
            guard !usedEvents.contains(ei), ev.action.contains("Check-in") else { continue }
            let diff = abs(rkToMins(ev.date, ev.time) - tripMins)
            if diff < bestDiff { bestDiff = diff; bestCiIdx = ei }
        }
        let ciEv: RejsekortEvent? = (bestCiIdx >= 0 && bestDiff <= 10) ? events[bestCiIdx] : nil
        var coEv: RejsekortEvent?
        if let ciEv {
            usedEvents.insert(bestCiIdx)
            let ciMins = rkToMins(ciEv.date, ciEv.time)
            for (ej, ev2) in events.enumerated() {
                guard !usedEvents.contains(ej), ev2.action.contains("🏁 Check-out") else { continue }
                if rkToMins(ev2.date, ev2.time) >= ciMins { coEv = ev2; usedEvents.insert(ej); break }
            }
        }

        let useCoFromTcst = !trip.dstDate.isEmpty
        if useCoFromTcst {
            let dstMinsVal = rkToMins(trip.dstDate, trip.dstTime)
            for (ek, ev) in events.enumerated() {
                guard !usedEvents.contains(ek) else { continue }
                if abs(rkToMins(ev.date, ev.time) - dstMinsVal) <= 5 { usedEvents.insert(ek); break }
            }
        }
        // trip.priceStr (here: priceStr) is set unconditionally above as
        // "<kr>,<oere> kr", so it's never empty -- this charge-based
        // fallback is dead code in the original too (tPriceStr = trip.priceStr
        // || ""; if (!tPriceStr && chargeOere > 0) ...), kept for parity.
        let chargeOere = coEv?.charge ?? 0
        var tPriceStr = priceStr
        if tPriceStr.isEmpty, chargeOere > 0 {
            tPriceStr = "\(chargeOere / 100),\(String(format: "%02d", chargeOere % 100)) kr"
        }
        paired.append(RejsekortTrip(
            priceStr: tPriceStr, action: "Check-in", operatorAID: ciEv?.operatorAID ?? 0,
            ciDate: ciEv?.date ?? trip.date, ciTime: ciEv?.time ?? trip.time,
            coDate: useCoFromTcst ? trip.dstDate : (coEv?.date ?? ""),
            coTime: useCoFromTcst ? trip.dstTime : (coEv?.time ?? ""),
            ciLoc: ciEv?.location ?? trip.location,
            coLoc: useCoFromTcst ? trip.dstLocation : (coEv?.location ?? 0)))
    }
    for (eu, uev) in events.enumerated() where !usedEvents.contains(eu) {
        var uPriceStr = ""
        if uev.charge > 0 { uPriceStr = "\(uev.charge / 100),\(String(format: "%02d", uev.charge % 100)) kr" }
        let isTopUp = uev.action.contains("Top-up")
        paired.append(RejsekortTrip(
            priceStr: uPriceStr, action: uev.action, operatorAID: uev.operatorAID,
            ciDate: (uev.action.contains("Check-in") || isTopUp) ? uev.date : "",
            ciTime: (uev.action.contains("Check-in") || isTopUp) ? uev.time : "",
            coDate: uev.action.contains("🏁 Check-out") ? uev.date : "",
            coTime: uev.action.contains("🏁 Check-out") ? uev.time : "",
            ciLoc: isTopUp ? 0 : (uev.action.contains("Check-in") ? uev.location : 0),
            coLoc: uev.action.contains("🏁 Check-out") ? uev.location : 0))
    }

    card.trips = Array(paired.prefix(10))
    return card
}

private func formatCardNumber(rawNo: String) -> String {
    let digit = luhnCheckDigit(rawNo)
    let fullNo = rawNo + String(digit)
    let a = Array(fullNo)
    return "\(String(a[0..<6])) \(String(a[6..<9])) \(String(a[9..<12])) \(String(a[12..<15])) \(String(a[15...]))"
}

/// Used by the extended/sector-scan TCCP card-number path. Note this doubles
/// the OPPOSITE parity of `luhnCheckDigit` below (even position-from-right,
/// starting with the rightmost digit itself) -- that's not a typo here, the
/// original QML genuinely uses two different doubling parities for its two
/// card-number formats (compare the `% 2 === 1` loop in the simple-TCCP path
/// to the `% 2 === 0` loop in the extended-TCCP path), so both are kept.
private func luhnFormatAlt(_ main: String) -> String {
    let digits = main.replacingOccurrences(of: " ", with: "")
    return "\(main) \(luhnCheckDigitAlt(digits))"
}

private func luhnCheckDigitAlt(_ digits: String) -> Int {
    let d = Array(digits).compactMap { $0.wholeNumberValue }
    var total = 0
    for (i, dv) in d.reversed().enumerated() {
        var v = dv
        if i % 2 == 0 { v *= 2; if v > 9 { v -= 9 } }
        total += v
    }
    return (10 - (total % 10)) % 10
}

private func luhnCheckDigit(_ digits: String) -> Int {
    let d = Array(digits).compactMap { $0.wholeNumberValue }
    var total = 0
    for (i, dv) in d.reversed().enumerated() {
        var v = dv
        if i % 2 == 1 { v *= 2; if v > 9 { v -= 9 } }
        total += v
    }
    return (10 - (total % 10)) % 10
}
