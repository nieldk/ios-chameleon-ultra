// Swift-callable wrappers around the vendored PM3-style MIFARE Classic key-recovery
// tools (software/src/{nested,nested_util,darkside,mfkey,crapto1}.c in the firmware
// repo). Those files are standalone CLI programs (argv-driven, print to stdout); these
// wrappers lift their core loops out of main() so ChameleonKit can call them directly
// in-process, with no subprocess spawning (not available in the iOS sandbox).
#include <stdlib.h>
#include <string.h>
#include "mfc_crypto.h"
#include "crapto1.h"
#include "nested_util.h"
#include "mfkey.h"
#include "parity.h"

uint64_t *mfc_nested_recover(uint32_t authuid, uint32_t dist,
                              const MfcNestedSample *samples, uint32_t sampleCount,
                              uint32_t *outCount) {
    *outCount = 0;
    if (samples == NULL || sampleCount == 0) return NULL;

    NtpKs1 *pNK = NULL;
    uint32_t built = 0;

    // Mirrors nested.c's main(): for each acquired (nt, nt_enc, par) sample, probe a
    // window of +/-14 candidate nonce-distances around the measured `dist`, keeping
    // only the ones whose parity checks out (valid_nonce).
    for (uint32_t s = 0; s < sampleCount; s++) {
        uint8_t parArr[3] = {0, 0, 0};
        if (samples[s].par != 0) {
            for (int m = 0; m < 3; m++) parArr[m] = (samples[s].par >> m) & 0x01;
        }
        uint32_t nttest = prng_successor(samples[s].nt, dist - 14);
        for (uint32_t m = dist - 14; m <= dist + 14; m += 1) {
            uint32_t ks1 = samples[s].ntEnc ^ nttest;
            if (valid_nonce(nttest, samples[s].ntEnc, ks1, parArr)) {
                void *tmp = realloc(pNK, sizeof(NtpKs1) * (built + 1));
                if (tmp == NULL) { free(pNK); return NULL; }
                pNK = tmp;
                pNK[built].ntp = nttest;
                pNK[built].ks1 = ks1;
                built++;
            }
            nttest = prng_successor(nttest, 1);
        }
    }

    if (built == 0) return NULL;

    uint32_t keyCount = 0;
    uint64_t *keys = nested(pNK, built, authuid, &keyCount);
    free(pNK);
    *outCount = keyCount;
    return keys;
}

static bool append_unique(uint64_t **acc, uint32_t *accCount, uint64_t key) {
    for (uint32_t i = 0; i < *accCount; i++) {
        if ((*acc)[i] == key) return true;
    }
    void *tmp = realloc(*acc, sizeof(uint64_t) * (*accCount + 1));
    if (tmp == NULL) return false;
    *acc = tmp;
    (*acc)[*accCount] = key;
    (*accCount)++;
    return true;
}

uint64_t *mfc_darkside_recover(uint32_t uid, const MfcDarksideSample *samples,
                                uint32_t sampleCount, uint32_t *outCount) {
    *outCount = 0;
    if (samples == NULL || sampleCount == 0) return NULL;

    uint64_t *lastKeylist = NULL;
    uint64_t *acc = NULL;
    uint32_t accCount = 0;

    // Mirrors darkside.c's main(): each acquisition yields a (possibly large)
    // candidate list via nonce2key(); when the tag only gives parity-zero responses
    // (par_list == 0) a single acquisition isn't enough to narrow to one key, so
    // candidate lists from successive parity-zero acquisitions are intersected until
    // only the real key (or a small handful) remains. The original tool prints a
    // round's candidates as soon as it narrows to any, even if a later round's
    // intersection temporarily empties back out (noisy acquisition) — so results are
    // accumulated across every round here, not just read off the final round.
    for (uint32_t i = 0; i < sampleCount; i++) {
        uint64_t *thisList = NULL;
        uint32_t keycount = nonce2key(uid, samples[i].nt, samples[i].nr, samples[i].ar,
                                       samples[i].parList, samples[i].ksList, &thisList);
        if (keycount == 0) { free(thisList); continue; }

        if (samples[i].parList == 0) {
            qsort(thisList, keycount, sizeof(*thisList), compare_uint64);
            uint32_t merged = intersection(lastKeylist, thisList);
            if (merged == 0) {
                free(lastKeylist);
                lastKeylist = thisList;
                continue;
            }
            // intersection() writes the merged result into lastKeylist in place.
            if (lastKeylist != thisList) free(thisList);
            for (uint32_t j = 0; j < merged; j++) {
                if (!append_unique(&acc, &accCount, lastKeylist[j])) {
                    free(lastKeylist); free(acc); return NULL;
                }
            }
        } else {
            for (uint32_t j = 0; j < keycount; j++) {
                if (!append_unique(&acc, &accCount, thisList[j])) {
                    free(thisList); free(lastKeylist); free(acc); return NULL;
                }
            }
            free(thisList);
        }
    }

    free(lastKeylist);
    if (accCount == 0) { free(acc); return NULL; }
    *outCount = accCount;
    return acc;
}

// mfkey64 -- see mfc_crypto.h. Same crapto1 calls and rollback order as
// software/src/mfkey64.c's main(), with no decrypt-trailing-traffic step
// (we only ever have the 5 auth values here, no further {enc} blocks).
bool mfc_key64_recover(uint32_t uid, uint32_t nt, uint32_t nrEnc, uint32_t arEnc,
                        uint32_t atEnc, uint64_t *outKey) {
    uint32_t p64 = prng_successor(nt, 64);
    uint32_t ks2 = arEnc ^ p64;
    uint32_t ks3 = atEnc ^ prng_successor(p64, 32);

    struct Crypto1State *revstate = lfsr_recovery64(ks2, ks3);
    if (revstate == NULL) return false;

    lfsr_rollback_word(revstate, 0, 0);
    lfsr_rollback_word(revstate, 0, 0);
    lfsr_rollback_word(revstate, nrEnc, 1);
    lfsr_rollback_word(revstate, uid ^ nt, 0);
    crypto1_get_lfsr(revstate, outKey);
    crypto1_destroy(revstate);
    return true;
}

// mfkey32 -- see mfc_crypto.h. Same crapto1 calls, candidate-filter loop and
// verification step as software/src/mfkey32.c's main() (uid/nt are the SAME
// for both log entries; only nr/ar differ between the two auths).
bool mfc_key32_recover(uint32_t uid, uint32_t nt, uint32_t nr0Enc, uint32_t ar0Enc,
                        uint32_t nr1Enc, uint32_t ar1Enc, uint64_t *outKey) {
    uint32_t p64 = prng_successor(nt, 64);
    struct Crypto1State *s = lfsr_recovery32(ar0Enc ^ p64, 0);
    if (s == NULL) return false;

    bool found = false;
    for (struct Crypto1State *t = s; t->odd | t->even; ++t) {
        lfsr_rollback_word(t, 0, 0);
        lfsr_rollback_word(t, nr0Enc, 1);
        lfsr_rollback_word(t, uid ^ nt, 0);
        crypto1_get_lfsr(t, outKey);

        crypto1_word(t, uid ^ nt, 0);
        crypto1_word(t, nr1Enc, 1);
        if (ar1Enc == (crypto1_word(t, 0, 0) ^ p64)) { found = true; break; }
    }
    free(s);
    return found;
}

// mfkey32v2 ("Moebius") -- see mfc_crypto.h. Same as mfkey32 but the two log
// entries carry different tag nonces nt0/nt1, ported from
// software/src/mfkey32v2.c's main().
bool mfc_key32v2_recover(uint32_t uid, uint32_t nt0, uint32_t nr0Enc, uint32_t ar0Enc,
                          uint32_t nt1, uint32_t nr1Enc, uint32_t ar1Enc, uint64_t *outKey) {
    uint32_t p64 = prng_successor(nt0, 64);
    uint32_t p64b = prng_successor(nt1, 64);
    struct Crypto1State *s = lfsr_recovery32(ar0Enc ^ p64, 0);
    if (s == NULL) return false;

    bool found = false;
    for (struct Crypto1State *t = s; t->odd | t->even; ++t) {
        lfsr_rollback_word(t, 0, 0);
        lfsr_rollback_word(t, nr0Enc, 1);
        lfsr_rollback_word(t, uid ^ nt0, 0);
        crypto1_get_lfsr(t, outKey);

        crypto1_word(t, uid ^ nt1, 0);
        crypto1_word(t, nr1Enc, 1);
        if (ar1Enc == (crypto1_word(t, 0, 0) ^ p64b)) { found = true; break; }
    }
    free(s);
    return found;
}
