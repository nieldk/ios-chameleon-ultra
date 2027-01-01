#ifndef CU_CAPSTONE_SHIM_H
#define CU_CAPSTONE_SHIM_H
#include <stdint.h>
#include <stddef.h>

// One decoded row, matching what GdbClient::decode() (gdbclient.cpp) builds
// per instruction -- but with Capstone's variable-length mnemonic/op_str and
// raw bytes already rendered to fixed, null-terminated C strings here, so
// the Swift side never has to touch Capstone's own fixed-size struct fields
// (which import as opaque tuples, not Strings).
typedef struct {
    uint32_t address;
    uint8_t  size;
    char     hex[33];   // up to 16 bytes, 2 hex chars each, NUL-terminated
    char     text[192]; // "mnemonic op_str" (Thumb halfwords are re-split in Swift)
} CUInsn;

// Decodes ARM Thumb-2 (Cortex-M class) code starting at `base` -- same mode
// as GdbClient::decode(): CS_ARCH_ARM | CS_MODE_THUMB | CS_MODE_MCLASS, with
// CS_OPT_SKIPDATA on so a literal pool shows as .byte instead of aborting
// the whole decode. Writes up to `max_out` rows into `out`, returns the
// count actually written (0 if Capstone itself failed to open).
size_t cu_disasm_thumb2(const uint8_t *code, size_t code_len, uint32_t base, CUInsn *out, size_t max_out);

#endif
