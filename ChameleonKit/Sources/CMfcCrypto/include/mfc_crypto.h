#ifndef MFC_CRYPTO_H
#define MFC_CRYPTO_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// One (nt, nt_enc, par) sample from a single mf1_nested_acquire exchange,
// matching the firmware/CLI wire format exactly (par is the raw byte).
typedef struct {
    uint32_t nt;
    uint32_t ntEnc;
    uint8_t  par;
} MfcNestedSample;

// Nested-attack key recovery (PM3 "nested" tool, ported from software/src/nested.c
// + nested_util.c). authuid/dist come from mf1_detect_nt_dist; samples come from one
// or more mf1_nested_acquire calls against the same target block/key type (more
// samples shrink the candidate list, usually to exactly one key).
// Returns a malloc'd array of candidate keys (6-byte key in the low 48 bits of each
// uint64_t); caller must free(). NULL / *outCount == 0 if nothing recovered.
uint64_t *mfc_nested_recover(uint32_t authuid, uint32_t dist,
                              const MfcNestedSample *samples, uint32_t sampleCount,
                              uint32_t *outCount);

// One acquisition from mf1_darkside_acquire, matching the firmware/CLI wire format.
typedef struct {
    uint32_t nt;
    uint32_t nr;
    uint32_t ar;
    uint64_t parList;
    uint64_t ksList;
} MfcDarksideSample;

// Darkside-attack key recovery (PM3 "darkside" tool, ported from software/src/darkside.c
// + mfkey.c). Pass every acquisition collected so far (the firmware's "first_recover"
// acquire, then repeat acquires); when a sample's parList == 0 ("parity-zero" tags) the
// candidates are intersected across calls the same way the PM3 tool does, so pass the
// FULL running list every time, not just the newest sample.
// Returns a malloc'd array of 6-byte keys packed into uint64_t, caller must free().
uint64_t *mfc_darkside_recover(uint32_t uid, const MfcDarksideSample *samples,
                                uint32_t sampleCount, uint32_t *outCount);

// mfkey64: recovers the key directly from ONE complete authentication exchange
// (uid, tag nonce nt, encrypted reader challenge/response nr/ar, and the tag's
// encrypted {at} response), no parity-bit leakage needed -- ported from
// software/src/mfkey64.c's main(), same crapto1 calls, same rollback order,
// just without its CLI argv/printf scaffolding.
// Returns true and fills *outKey (6-byte key in the low 48 bits) on success.
bool mfc_key64_recover(uint32_t uid, uint32_t nt, uint32_t nrEnc, uint32_t arEnc,
                        uint32_t atEnc, uint64_t *outKey);

// mfkey32: recovers the key from a GENUINE reader authenticating against our
// own emulated card (the opposite direction from mfkey64) -- these come from
// mf1_detection_log entries, two of them against the SAME tag nonce nt,
// ported from software/src/mfkey32.c's main().
bool mfc_key32_recover(uint32_t uid, uint32_t nt, uint32_t nr0Enc, uint32_t ar0Enc,
                        uint32_t nr1Enc, uint32_t ar1Enc, uint64_t *outKey);

// mfkey32v2 ("Moebius"): same as mfkey32 but the two detection-log entries
// have DIFFERENT tag nonces (nt0/nt1) rather than needing a repeat of the
// same nt -- ported from software/src/mfkey32v2.c's main().
bool mfc_key32v2_recover(uint32_t uid, uint32_t nt0, uint32_t nr0Enc, uint32_t ar0Enc,
                          uint32_t nt1, uint32_t nr1Enc, uint32_t ar1Enc, uint64_t *outKey);

#ifdef __cplusplus
}
#endif

#endif
