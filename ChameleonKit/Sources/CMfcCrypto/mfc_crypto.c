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
