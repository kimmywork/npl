/* Dynamically extensible reader hooks (readtables).
 *
 * A readtable is a 3-element Scheme vector stored in the GC-rooted parameter
 * g_current_readtable (or #f when inactive):
 *   #(char-macros hash-macros custom-reader)
 * where char-macros and hash-macros are alists ((ch . proc) ...), and
 * custom-reader is #f or a 1-arg procedure (proc port).
 */

#include "read-internal.h"
#include "port.h"
#include <stddef.h>

static NplVal g_current_readtable = 2;

static void ensure_readtable_param(void)
{
    if (g_current_readtable == 2) {
        npl_gc_root(&g_current_readtable);
        g_current_readtable = npl_make_parameter(npl_nil(), npl_false());
    }
}

NplVal npl_current_readtable_param(NplVal ignored)
{
    ensure_readtable_param();
    return g_current_readtable;
}

static NplVal active_readtable(void)
{
    if (g_current_readtable == 2) return npl_false();
    NplVal rt = npl_parameter_ref(g_current_readtable);
    if (!npl_is_boxed(rt) || npl_header(rt)->tag != BOX_VECTOR)
        return npl_false();
    NplVector *vec = (NplVector *)npl_header(rt);
    if (vec->length < 3) return npl_false();
    return rt;
}

static void flush_reader_lookahead(NplDatumReader *reader)
{
    if (reader->has_lookahead) {
        int ch = reader->lookahead;
        reader->has_lookahead = 0;
        if (ch != EOF) {
            uint8_t bytes[4];
            size_t count = npl_utf8_encode_internal((uint32_t)ch, bytes);
            npl_port_unread_bytes_internal(reader->port, bytes, count);
        }
    }
}

static NplVal lookup_char_handler(NplVal alist, int code)
{
    NplVal target = npl_char((uint32_t)code);
    for (NplVal cur = alist; npl_is_pair(cur); cur = npl_cdr(cur)) {
        NplVal entry = npl_car(cur);
        if (npl_is_pair(entry) && npl_car(entry) == target)
            return npl_cdr(entry);
    }
    return npl_false();
}

int npl_read_ext_custom_reader(NplDatumReader *reader, NplVal *out)
{
    NplVal rt = active_readtable();
    if (rt == npl_false()) return 0;
    NplVal fn = npl_vector_ref(rt, npl_fixnum(2));
    if (fn == npl_false()) return 0;
    flush_reader_lookahead(reader);
    NplVal port_val = (NplVal)(uintptr_t)reader->port | TAG_BOXED;
    NplVal args[1] = { port_val };
    *out = npl_apply_sync(fn, 1, args);
    return 1;
}

int npl_read_ext_char_hook(NplDatumReader *reader, int code, NplVal *out)
{
    if (reader->in_directive || code < 0) return 0;
    NplVal rt = active_readtable();
    if (rt == npl_false()) return 0;
    NplVal fn = lookup_char_handler(npl_vector_ref(rt, npl_fixnum(0)), code);
    if (fn == npl_false()) return 0;
    flush_reader_lookahead(reader);
    NplVal port_val = (NplVal)(uintptr_t)reader->port | TAG_BOXED;
    NplVal args[2] = { port_val, npl_char((uint32_t)code) };
    *out = npl_apply_sync(fn, 2, args);
    return 1;
}

int npl_read_ext_hash_hook(NplDatumReader *reader, int code, NplVal *out)
{
    if (reader->in_directive || code < 0) return 0;
    NplVal rt = active_readtable();
    if (rt == npl_false()) return 0;
    NplVal fn = lookup_char_handler(npl_vector_ref(rt, npl_fixnum(1)), code);
    if (fn == npl_false()) return 0;
    flush_reader_lookahead(reader);
    NplVal port_val = (NplVal)(uintptr_t)reader->port | TAG_BOXED;
    NplVal args[2] = { port_val, npl_char((uint32_t)code) };
    *out = npl_apply_sync(fn, 2, args);
    return 1;
}
