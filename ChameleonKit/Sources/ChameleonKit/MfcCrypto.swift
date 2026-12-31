import Foundation
import CMfcCrypto

/// Big-endian 6-byte MIFARE key from a 48-bit value packed into a uint64_t (the
/// format mfc_nested_recover/mfc_darkside_recover return keys in).
private func mfcKeyData(_ packed: UInt64) -> Data {
    Data((0..<6).map { UInt8((packed >> (40 - $0 * 8)) & 0xFF) })
}

/// On-device port of PM3's "nested" and "darkside" MIFARE Classic key-recovery tools
/// (software/src/{nested,nested_util,darkside,mfkey,crapto1}.c in the firmware repo).
/// The CLI and the Sailfish app both run these by shelling out to compiled binaries;
/// iOS can't spawn subprocesses, so the C sources are compiled straight into the app
/// (see the CMfcCrypto target) and called here with no external process involved.
///
/// Hardnested and static-nested are NOT ported (hardnested's bitslice bruteforce is
/// SIMD-tuned for desktop CPUs; static-nested only matters for a specific backdoor
/// card variant) — acquisition for those still works, but solving the collected
/// nonces into a key currently needs a PC with the CLI tools.
public enum MfcCrypto {
    /// Nested-attack recovery. `authuid`/`dist` come from `mf1DetectNtDist`; `samples`
    /// are one or more `mf1NestedAcquire` results against the SAME target block/key
    /// type — more samples narrow the candidate list, usually down to exactly one key.
    public static func nestedRecover(authuid: UInt32, dist: UInt32, samples: [NestedNt]) -> [Data] {
        guard !samples.isEmpty else { return [] }
        let cSamples = samples.map { MfcNestedSample(nt: $0.nt, ntEnc: $0.ntEnc, par: $0.par ?? 0) }
        var count: UInt32 = 0
        let keys: UnsafeMutablePointer<UInt64>? = cSamples.withUnsafeBufferPointer { buf in
            mfc_nested_recover(authuid, dist, buf.baseAddress, UInt32(buf.count), &count)
        }
        guard let keys, count > 0 else { return [] }
        defer { free(keys) }
        return (0..<Int(count)).map { mfcKeyData(keys[$0]) }
    }

    /// Darkside-attack recovery. Pass every `mf1DarksideAcquire` result collected so
    /// far for this tag (the first acquire with `firstRecover: true`, then further
    /// acquires with it false) — candidates from parity-zero tags are intersected
    /// progressively across the whole history, matching the PM3 tool's behavior, so
    /// always pass the full running list rather than just the newest sample.
    public static func darksideRecover(samples: [DarksideResult]) -> [Data] {
        guard !samples.isEmpty else { return [] }
        let uid = samples[0].uid
        let cSamples = samples.map {
            MfcDarksideSample(nt: $0.nt1, nr: $0.nr, ar: $0.ar, parList: $0.par, ksList: $0.ks1)
        }
        var count: UInt32 = 0
        let keys: UnsafeMutablePointer<UInt64>? = cSamples.withUnsafeBufferPointer { buf in
            mfc_darkside_recover(uid, buf.baseAddress, UInt32(buf.count), &count)
        }
        guard let keys, count > 0 else { return [] }
        defer { free(keys) }
        return (0..<Int(count)).map { mfcKeyData(keys[$0]) }
    }

    /// mfkey64: recovers the key directly from one complete auth exchange, no
    /// second session needed (unlike mfkey32, which needs two). Takes the raw
    /// encrypted nonces from an Hf14aNonce (Hf14aTrace.swift) -- uid/nt/nr/ar/at
    /// as hex strings exactly as captured on the wire.
    public static func key64Recover(uid: Data, nt: Data, nr: Data, ar: Data, at: Data) -> Data? {
        guard uid.count == 4, nt.count == 4, nr.count == 4, ar.count == 4, at.count == 4 else { return nil }
        func be32(_ d: Data) -> UInt32 { d.reduce(0) { ($0 << 8) | UInt32($1) } }
        var key: UInt64 = 0
        let ok = mfc_key64_recover(be32(uid), be32(nt), be32(nr), be32(ar), be32(at), &key)
        return ok ? mfcKeyData(key) : nil
    }

    /// mfkey32: recovers the key from TWO reader-authentication log entries
    /// against the SAME tag nonce (`nt`) -- the usual case from
    /// `mf1DetectionLog()` when our emulated card wasn't re-nonced between
    /// the two auths. `uid` is the emulated card's UID.
    public static func key32Recover(uid: Data, nt: Data, nr0: Data, ar0: Data, nr1: Data, ar1: Data) -> Data? {
        guard [uid, nt, nr0, ar0, nr1, ar1].allSatisfy({ $0.count == 4 }) else { return nil }
        func be32(_ d: Data) -> UInt32 { d.reduce(0) { ($0 << 8) | UInt32($1) } }
        var key: UInt64 = 0
        let ok = mfc_key32_recover(be32(uid), be32(nt), be32(nr0), be32(ar0), be32(nr1), be32(ar1), &key)
        return ok ? mfcKeyData(key) : nil
    }

    /// mfkey32v2 ("Moebius"): same as key32Recover but for two log entries
    /// with DIFFERENT tag nonces (nt0/nt1) -- use this when the two auths
    /// were re-nonced in between.
    public static func key32v2Recover(uid: Data, nt0: Data, nr0: Data, ar0: Data, nt1: Data, nr1: Data, ar1: Data) -> Data? {
        guard [uid, nt0, nr0, ar0, nt1, nr1, ar1].allSatisfy({ $0.count == 4 }) else { return nil }
        func be32(_ d: Data) -> UInt32 { d.reduce(0) { ($0 << 8) | UInt32($1) } }
        var key: UInt64 = 0
        let ok = mfc_key32v2_recover(be32(uid), be32(nt0), be32(nr0), be32(ar0), be32(nt1), be32(nr1), be32(ar1), &key)
        return ok ? mfcKeyData(key) : nil
    }
}
