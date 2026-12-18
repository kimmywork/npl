/* Native compact numeric buffer backend for (npl data typed-vector).
 * Operates directly on GC-managed R7RS NplBytevector buffers using
 * type-safe memcpy access, dynamic host endianness detection, and
 * exact range checking via NPL runtime FFI helpers.
 */
#include "npl.h"

#include <limits.h>
#include <stdint.h>
#include <string.h>

enum {
    TV_S8  = 1,
    TV_U16 = 2,
    TV_S16 = 3,
    TV_U32 = 4,
    TV_S32 = 5,
    TV_U64 = 6,
    TV_S64 = 7,
    TV_F32 = 8,
    TV_F64 = 9
};

static inline size_t tv_width(int64_t tid) {
    switch (tid) {
        case TV_S8:  return 1;
        case TV_U16:
        case TV_S16: return 2;
        case TV_U32:
        case TV_S32:
        case TV_F32: return 4;
        case TV_U64:
        case TV_S64:
        case TV_F64: return 8;
        default:     return 0;
    }
}

static inline NplBytevector *check_bv(NplVal v, const char *who) {
    if (!npl_is_ptr(v) || npl_header(v)->tag != BOX_BYTEVECTOR)
        npl_primitive_error(who, "expected bytevector", v);
    return (NplBytevector *)npl_header(v);
}

/* Returns 0 for little-endian, 1 for big-endian (detected dynamically). */
NplVal npl_tv_native_endian(NplVal ignored) {
    (void)ignored;
    uint16_t probe = 0x0102;
    uint8_t first = 0;
    memcpy(&first, &probe, 1);
    return npl_fixnum(first == 0x02 ? 0 : 1);
}

NplVal npl_tv_ref(NplVal bv_val, NplVal type_val, NplVal idx_val) {
    NplBytevector *bv = check_bv(bv_val, "typed-vector-ref");
    if (!npl_is_fixnum(type_val) || !npl_is_fixnum(idx_val))
        npl_primitive_error("typed-vector-ref", "invalid type or index", idx_val);
    int64_t tid = npl_fixnum_value(type_val);
    size_t w = tv_width(tid);
    if (w == 0)
        npl_primitive_error("typed-vector-ref", "unknown typed-vector type", type_val);
    int64_t idx = npl_fixnum_value(idx_val);
    size_t count = (size_t)bv->length / w;
    if (idx < 0 || (size_t)idx >= count)
        npl_primitive_error("typed-vector-ref", "index out of range", idx_val);

    const uint8_t *p = bv->data + (size_t)idx * w;
    switch (tid) {
        case TV_S8:  { int8_t   v; memcpy(&v, p, 1); return npl_fixnum((int64_t)v); }
        case TV_U16: { uint16_t v; memcpy(&v, p, 2); return npl_fixnum((int64_t)v); }
        case TV_S16: { int16_t  v; memcpy(&v, p, 2); return npl_fixnum((int64_t)v); }
        case TV_U32: { uint32_t v; memcpy(&v, p, 4); return npl_fixnum((int64_t)v); }
        case TV_S32: { int32_t  v; memcpy(&v, p, 4); return npl_fixnum((int64_t)v); }
        case TV_U64: { uint64_t v; memcpy(&v, p, 8); return npl_ffi_from_uint64(v); }
        case TV_S64: { int64_t  v; memcpy(&v, p, 8); return npl_ffi_from_int64(v); }
        case TV_F32: { float    v; memcpy(&v, p, 4); return npl_ffi_from_double((double)v); }
        case TV_F64: { double   v; memcpy(&v, p, 8); return npl_ffi_from_double(v); }
        default:     return npl_false();
    }
}

static void encode_elem(int64_t tid, NplVal val, uint8_t out[8], const char *who) {
    switch (tid) {
        case TV_S8: {
            int8_t v = (int8_t)npl_ffi_to_int64(val, INT8_MIN, INT8_MAX, "int8", who);
            memcpy(out, &v, 1);
            break;
        }
        case TV_U16: {
            uint16_t v = (uint16_t)npl_ffi_to_uint64(val, UINT16_MAX, "uint16", who);
            memcpy(out, &v, 2);
            break;
        }
        case TV_S16: {
            int16_t v = (int16_t)npl_ffi_to_int64(val, INT16_MIN, INT16_MAX, "int16", who);
            memcpy(out, &v, 2);
            break;
        }
        case TV_U32: {
            uint32_t v = (uint32_t)npl_ffi_to_uint64(val, UINT32_MAX, "uint32", who);
            memcpy(out, &v, 4);
            break;
        }
        case TV_S32: {
            int32_t v = (int32_t)npl_ffi_to_int64(val, INT32_MIN, INT32_MAX, "int32", who);
            memcpy(out, &v, 4);
            break;
        }
        case TV_U64: {
            uint64_t v = npl_ffi_to_uint64(val, UINT64_MAX, "uint64", who);
            memcpy(out, &v, 8);
            break;
        }
        case TV_S64: {
            int64_t v = npl_ffi_to_int64(val, INT64_MIN, INT64_MAX, "int64", who);
            memcpy(out, &v, 8);
            break;
        }
        case TV_F32: {
            float v = npl_is_fixnum(val)
                ? (float)npl_fixnum_value(val)
                : (float)npl_ffi_to_double(val, who);
            memcpy(out, &v, 4);
            break;
        }
        case TV_F64: {
            double v = npl_ffi_to_double(val, who);
            memcpy(out, &v, 8);
            break;
        }
        default:
            npl_primitive_error(who, "unknown typed-vector type", npl_fixnum(tid));
    }
}

NplVal npl_tv_set(NplVal bv_val, NplVal type_val, NplVal idx_val, NplVal val) {
    NplBytevector *bv = check_bv(bv_val, "typed-vector-set!");
    if (!npl_is_fixnum(type_val) || !npl_is_fixnum(idx_val))
        npl_primitive_error("typed-vector-set!", "invalid type or index", idx_val);
    int64_t tid = npl_fixnum_value(type_val);
    size_t w = tv_width(tid);
    if (w == 0)
        npl_primitive_error("typed-vector-set!", "unknown typed-vector type", type_val);
    int64_t idx = npl_fixnum_value(idx_val);
    size_t count = (size_t)bv->length / w;
    if (idx < 0 || (size_t)idx >= count)
        npl_primitive_error("typed-vector-set!", "index out of range", idx_val);

    uint8_t buf[8];
    encode_elem(tid, val, buf, "typed-vector-set!");
    memcpy(bv->data + (size_t)idx * w, buf, w);
    return npl_true();
}

NplVal npl_tv_fill(NplVal bv_val, NplVal type_val, NplVal val,
                   NplVal start_val, NplVal end_val) {
    NplBytevector *bv = check_bv(bv_val, "typed-vector-fill!");
    if (!npl_is_fixnum(type_val) || !npl_is_fixnum(start_val) || !npl_is_fixnum(end_val))
        npl_primitive_error("typed-vector-fill!", "invalid arguments", start_val);
    int64_t tid = npl_fixnum_value(type_val);
    size_t w = tv_width(tid);
    if (w == 0)
        npl_primitive_error("typed-vector-fill!", "unknown typed-vector type", type_val);
    int64_t start = npl_fixnum_value(start_val);
    int64_t end = npl_fixnum_value(end_val);
    int64_t count = (int64_t)((size_t)bv->length / w);
    if (start < 0 || start > end || end > count)
        npl_primitive_error("typed-vector-fill!", "invalid slice bounds", start_val);

    uint8_t buf[8];
    encode_elem(tid, val, buf, "typed-vector-fill!");
    uint8_t *dst = bv->data + (size_t)start * w;
    for (int64_t i = start; i < end; i++) {
        memcpy(dst, buf, w);
        dst += w;
    }
    return npl_true();
}

NplVal npl_tv_endian_copy(NplVal dst_val, NplVal src_val, NplVal start_val,
                          NplVal blen_val, NplVal width_val, NplVal swap_val) {
    NplBytevector *dst = check_bv(dst_val, "typed-vector-endian-copy");
    NplBytevector *src = check_bv(src_val, "typed-vector-endian-copy");
    if (!npl_is_fixnum(start_val) || !npl_is_fixnum(blen_val) ||
        !npl_is_fixnum(width_val) || !npl_is_fixnum(swap_val))
        npl_primitive_error("typed-vector-endian-copy", "invalid arguments", blen_val);
    int64_t start = npl_fixnum_value(start_val);
    int64_t blen = npl_fixnum_value(blen_val);
    int64_t w = npl_fixnum_value(width_val);
    int64_t swap = npl_fixnum_value(swap_val);
    if (start < 0 || blen < 0 || start > (int64_t)src->length || blen > (int64_t)src->length - start ||
        blen > (int64_t)dst->length || (w != 1 && w != 2 && w != 4 && w != 8) ||
        (blen % w) != 0)
        npl_primitive_error("typed-vector-endian-copy", "invalid bounds or width", blen_val);

    const uint8_t *s = src->data + (size_t)start;
    uint8_t *d = dst->data;
    if (!swap || w == 1) {
        if (blen > 0) memcpy(d, s, (size_t)blen);
    } else if (w == 2) {
        for (int64_t i = 0; i < blen; i += 2) {
            d[i]     = s[i + 1];
            d[i + 1] = s[i];
        }
    } else if (w == 4) {
        for (int64_t i = 0; i < blen; i += 4) {
            d[i]     = s[i + 3];
            d[i + 1] = s[i + 2];
            d[i + 2] = s[i + 1];
            d[i + 3] = s[i];
        }
    } else {
        for (int64_t i = 0; i < blen; i += 8) {
            d[i]     = s[i + 7];
            d[i + 1] = s[i + 6];
            d[i + 2] = s[i + 5];
            d[i + 3] = s[i + 4];
            d[i + 4] = s[i + 3];
            d[i + 5] = s[i + 2];
            d[i + 6] = s[i + 1];
            d[i + 7] = s[i];
        }
    }
    return npl_true();
}
