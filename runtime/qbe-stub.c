/* Weak hook for in-process QBE 1.3 compilation (P2.3).
 *
 * Normal user executables link only libnpl_runtime.a and get this weak stub
 * returning -1 (signaling external qbe fallback). The nplc binary links
 * libnpl_qbe.a before libnpl_runtime.a, overriding npl_qbe_compile_ssa_file
 * with the real in-process QBE compiler. */

#include "npl.h"
#include <stdlib.h>

#if defined(__GNUC__) || defined(__clang__)
__attribute__((weak))
#endif
int npl_qbe_compile_ssa_file(const char *ssa_path, const char *asm_path)
{
    (void)ssa_path;
    (void)asm_path;
    return -1;
}

NplVal npl_qbe_compile_ssa(NplVal ssa_val, NplVal asm_val)
{
    if (!npl_is_boxed(ssa_val) || npl_header(ssa_val)->tag != BOX_STRING ||
        !npl_is_boxed(asm_val) || npl_header(asm_val)->tag != BOX_STRING) {
        return npl_fixnum(1);
    }
    size_t ssa_len = 0, out_len = 0;
    int ssa_owned = 0, out_owned = 0;
    const char *ssa = npl_string_utf8(
        (const NplString *)npl_header(ssa_val), &ssa_len, &ssa_owned);
    const char *out = npl_string_utf8(
        (const NplString *)npl_header(asm_val), &out_len, &out_owned);
    int rc = -1;
    if (ssa && out) {
        rc = npl_qbe_compile_ssa_file(ssa, out);
    }
    if (ssa_owned) free((void *)ssa);
    if (out_owned) free((void *)out);
    return npl_fixnum(rc);
}
