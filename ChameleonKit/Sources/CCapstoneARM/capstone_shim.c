#include "include/capstone_shim.h"
#include <capstone/capstone.h>
#include <string.h>
#include <stdio.h>

size_t cu_disasm_thumb2(const uint8_t *code, size_t code_len, uint32_t base, CUInsn *out, size_t max_out)
{
    csh h;
    if (cs_open(CS_ARCH_ARM, (cs_mode)(CS_MODE_THUMB | CS_MODE_MCLASS), &h) != CS_ERR_OK)
        return 0;
    cs_option(h, CS_OPT_SKIPDATA, CS_OPT_ON);   // literal pools show as .byte

    cs_insn *insn = NULL;
    size_t n = cs_disasm(h, code, code_len, base, 0, &insn);

    size_t written = 0;
    for (size_t i = 0; i < n && written < max_out; i++) {
        CUInsn *row = &out[written];
        row->address = (uint32_t)insn[i].address;
        row->size = insn[i].size < sizeof(((cs_insn *)0)->bytes) ? insn[i].size : (uint8_t)sizeof(((cs_insn *)0)->bytes);

        row->hex[0] = '\0';
        for (int b = 0; b < row->size && b * 2 + 2 < (int)sizeof(row->hex); b++)
            snprintf(row->hex + b * 2, sizeof(row->hex) - (size_t)(b * 2), "%02x", insn[i].bytes[b]);

        if (insn[i].op_str[0])
            snprintf(row->text, sizeof(row->text), "%s %s", insn[i].mnemonic, insn[i].op_str);
        else
            snprintf(row->text, sizeof(row->text), "%s", insn[i].mnemonic);

        written++;
    }
    if (n) cs_free(insn, n);
    cs_close(&h);
    return written;
}
