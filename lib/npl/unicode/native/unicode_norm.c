/* (npl unicode) native backend — UAX #15 NFC/NFD/NFKC/NFKD, General_Category, Bidi_Class. */
#include "npl.h"
#include "unicode_norm_tables.h"

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define ARR_LEN(a) (sizeof(a) / sizeof((a)[0]))

/* Hangul constants (UAX #15) */
#define SBase  0xAC00U
#define LBase  0x1100U
#define VBase  0x1161U
#define TBase  0x11A7U
#define LCount 19U
#define VCount 21U
#define TCount 28U
#define NCount (VCount * TCount)
#define SCount (LCount * NCount)

static uint8_t lookup_ccc(uint32_t cp) {
    size_t lo = 0, hi = ARR_LEN(NPL_CCC_TABLE);
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        if (cp < NPL_CCC_TABLE[mid].cp) hi = mid;
        else if (cp > NPL_CCC_TABLE[mid].cp) lo = mid + 1;
        else return NPL_CCC_TABLE[mid].ccc;
    }
    return 0;
}

static const NplDecompEntry *lookup_decomp_tbl(const NplDecompEntry *tbl, size_t n, uint32_t cp) {
    size_t lo = 0, hi = n;
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        if (cp < tbl[mid].cp) hi = mid;
        else if (cp > tbl[mid].cp) lo = mid + 1;
        else return &tbl[mid];
    }
    return NULL;
}

static uint32_t lookup_comp(uint32_t first, uint32_t second) {
    /* Algorithmic Hangul composition */
    if (first >= LBase && first < LBase + LCount &&
        second >= VBase && second < VBase + VCount) {
        return SBase + ((first - LBase) * VCount + (second - VBase)) * TCount;
    }
    if (first >= SBase && first < SBase + SCount &&
        (first - SBase) % TCount == 0 &&
        second > TBase && second < TBase + TCount) {
        return first + (second - TBase);
    }
    size_t lo = 0, hi = ARR_LEN(NPL_COMP_PAIRS);
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        if (first < NPL_COMP_PAIRS[mid].first ||
            (first == NPL_COMP_PAIRS[mid].first && second < NPL_COMP_PAIRS[mid].second)) {
            hi = mid;
        } else if (first > NPL_COMP_PAIRS[mid].first ||
                   (first == NPL_COMP_PAIRS[mid].first && second > NPL_COMP_PAIRS[mid].second)) {
            lo = mid + 1;
        } else {
            return NPL_COMP_PAIRS[mid].composed;
        }
    }
    return 0;
}

static uint8_t lookup_range(const NplPropRange *tbl, size_t n, uint32_t cp) {
    size_t lo = 0, hi = n;
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        if (cp < tbl[mid].start) hi = mid;
        else if (cp > tbl[mid].end) lo = mid + 1;
        else return tbl[mid].val;
    }
    return 0;
}

typedef struct {
    uint32_t *data;
    size_t len;
    size_t cap;
} CpBuf;

static int cpbuf_push(CpBuf *b, uint32_t cp) {
    if (b->len >= b->cap) {
        size_t ncap = b->cap ? b->cap * 2 : 64;
        uint32_t *nd = (uint32_t *)realloc(b->data, ncap * sizeof(uint32_t));
        if (!nd) return -1;
        b->data = nd;
        b->cap = ncap;
    }
    b->data[b->len++] = cp;
    return 0;
}

static int decompose_cp(CpBuf *out, uint32_t cp, int compat) {
    if (cp >= SBase && cp < SBase + SCount) {
        uint32_t s = cp - SBase;
        uint32_t l = LBase + s / NCount;
        uint32_t v = VBase + (s % NCount) / TCount;
        uint32_t t = TBase + s % TCount;
        if (cpbuf_push(out, l) != 0 || cpbuf_push(out, v) != 0) return -1;
        if (t != TBase && cpbuf_push(out, t) != 0) return -1;
        return 0;
    }
    const NplDecompEntry *e = lookup_decomp_tbl(NPL_CANON_DECOMP, ARR_LEN(NPL_CANON_DECOMP), cp);
    if (!e && compat) {
        e = lookup_decomp_tbl(NPL_COMPAT_DECOMP, ARR_LEN(NPL_COMPAT_DECOMP), cp);
    }
    if (!e) return cpbuf_push(out, cp);
    for (uint8_t i = 0; i < e->len; i++) {
        if (decompose_cp(out, NPL_DECOMP_POOL[e->off + i], compat) != 0) return -1;
    }
    return 0;
}

/* Canonical ordering (UAX #15): stable O(n) ordering by CCC on each
 * combining sequence (fast insertion sort for runs <= 16, stable 256-bucket
 * counting sort for longer runs to avoid quadratic shifts). */
static void canonical_order(uint32_t *buf, size_t n) {
    size_t i = 0;
    while (i < n) {
        if (lookup_ccc(buf[i]) == 0) {
            i++;
            continue;
        }
        size_t start = i;
        while (i < n && lookup_ccc(buf[i]) != 0) i++;
        size_t len = i - start;
        if (len <= 1) continue;
        if (len <= 16) {
            for (size_t k = start + 1; k < i; k++) {
                uint32_t cur = buf[k];
                uint8_t ccc = lookup_ccc(cur);
                size_t j = k;
                while (j > start && lookup_ccc(buf[j - 1]) > ccc) {
                    buf[j] = buf[j - 1];
                    j--;
                }
                buf[j] = cur;
            }
        } else {
            size_t counts[256] = {0};
            uint8_t *cccs = (uint8_t *)malloc(len);
            uint32_t *tmp = (uint32_t *)malloc(len * sizeof(uint32_t));
            if (!cccs || !tmp) {
                free(cccs);
                free(tmp);
                /* Fallback to insertion sort if temporary buffers cannot be allocated */
                for (size_t k = start + 1; k < i; k++) {
                    uint32_t cur = buf[k];
                    uint8_t ccc = lookup_ccc(cur);
                    size_t j = k;
                    while (j > start && lookup_ccc(buf[j - 1]) > ccc) {
                        buf[j] = buf[j - 1];
                        j--;
                    }
                    buf[j] = cur;
                }
                continue;
            }
            for (size_t k = 0; k < len; k++) {
                uint8_t c = lookup_ccc(buf[start + k]);
                cccs[k] = c;
                counts[c]++;
            }
            size_t offsets[256];
            size_t sum = 0;
            for (int b = 0; b < 256; b++) {
                offsets[b] = sum;
                sum += counts[b];
            }
            for (size_t k = 0; k < len; k++) {
                tmp[offsets[cccs[k]]++] = buf[start + k];
            }
            memcpy(buf + start, tmp, len * sizeof(uint32_t));
            free(tmp);
            free(cccs);
        }
    }
}

/* Canonical composition (UAX #15) */
static size_t canonical_compose(uint32_t *buf, size_t n) {
    if (n < 2) return n;
    size_t starter_idx = (size_t)-1;
    int last_ccc = -1;
    size_t out_len = 0;
    for (size_t i = 0; i < n; i++) {
        uint32_t ch = buf[i];
        uint8_t ccc = lookup_ccc(ch);
        if (starter_idx != (size_t)-1 && (last_ccc < (int)ccc || last_ccc == 0)) {
            uint32_t comp = lookup_comp(buf[starter_idx], ch);
            if (comp != 0) {
                buf[starter_idx] = comp;
                continue;
            }
        }
        if (ccc == 0) {
            starter_idx = out_len;
            last_ccc = 0;
        } else {
            last_ccc = (int)ccc;
        }
        buf[out_len++] = ch;
    }
    return out_len;
}

/* UTF-8 decode / encode */
static size_t utf8_decode_next(const uint8_t *s, size_t len, size_t i, uint32_t *cp) {
    uint8_t b0 = s[i];
    if (b0 < 0x80) { *cp = b0; return i + 1; }
    if ((b0 & 0xE0) == 0xC0 && i + 1 < len) {
        uint8_t b1 = s[i + 1];
        if ((b1 & 0xC0) == 0x80) {
            uint32_t v = ((uint32_t)(b0 & 0x1F) << 6) | (uint32_t)(b1 & 0x3F);
            if (v >= 0x80) { *cp = v; return i + 2; }
        }
    } else if ((b0 & 0xF0) == 0xE0 && i + 2 < len) {
        uint8_t b1 = s[i + 1], b2 = s[i + 2];
        if ((b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80) {
            uint32_t v = ((uint32_t)(b0 & 0x0F) << 12) | ((uint32_t)(b1 & 0x3F) << 6) | (uint32_t)(b2 & 0x3F);
            if (v >= 0x800 && !(v >= 0xD800 && v <= 0xDFFF)) { *cp = v; return i + 3; }
        }
    } else if ((b0 & 0xF8) == 0xF0 && i + 3 < len) {
        uint8_t b1 = s[i + 1], b2 = s[i + 2], b3 = s[i + 3];
        if ((b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 && (b3 & 0xC0) == 0x80) {
            uint32_t v = ((uint32_t)(b0 & 0x07) << 18) | ((uint32_t)(b1 & 0x3F) << 12) |
                         ((uint32_t)(b2 & 0x3F) << 6) | (uint32_t)(b3 & 0x3F);
            if (v >= 0x10000 && v <= 0x10FFFF) { *cp = v; return i + 4; }
        }
    }
    *cp = 0xFFFD;
    return i + 1;
}

static size_t utf8_encode_cp(uint32_t cp, uint8_t *out) {
    if (cp < 0x80) {
        out[0] = (uint8_t)cp;
        return 1;
    } else if (cp < 0x800) {
        out[0] = (uint8_t)(0xC0 | (cp >> 6));
        out[1] = (uint8_t)(0x80 | (cp & 0x3F));
        return 2;
    } else if (cp < 0x10000) {
        out[0] = (uint8_t)(0xE0 | (cp >> 12));
        out[1] = (uint8_t)(0x80 | ((cp >> 6) & 0x3F));
        out[2] = (uint8_t)(0x80 | (cp & 0x3F));
        return 3;
    } else {
        out[0] = (uint8_t)(0xF0 | (cp >> 18));
        out[1] = (uint8_t)(0x80 | ((cp >> 12) & 0x3F));
        out[2] = (uint8_t)(0x80 | ((cp >> 6) & 0x3F));
        out[3] = (uint8_t)(0x80 | (cp & 0x3F));
        return 4;
    }
}

/* ---- Exported C primitives ---- */

/* form: 0=NFD, 1=NFC, 2=NFKD, 3=NFKC */
NplVal npl_unicode_normalize(NplVal str_val, NplVal form_val) {
    if (!npl_is_ptr(str_val) || npl_header(str_val)->tag != BOX_STRING)
        npl_primitive_error("string-normalize", "expected string", str_val);
    if (!npl_is_fixnum(form_val))
        npl_primitive_error("string-normalize", "invalid normalization form", form_val);
    int64_t form = npl_fixnum_value(form_val);
    if (form < 0 || form > 3)
        npl_primitive_error("string-normalize", "invalid normalization form", form_val);

    size_t slen = 0;
    int owned = 0;
    const char *utf8 = npl_string_utf8((const NplString *)npl_header(str_val), &slen, &owned);
    if (slen == 0) {
        if (owned) free((void *)utf8);
        return npl_string_from_utf8((const uint8_t *)"", 0, BOX_STRING);
    }

    int compat = (form == 2 || form == 3);
    int compose = (form == 1 || form == 3);

    CpBuf buf = {0};
    size_t i = 0;
    while (i < slen) {
        uint32_t cp = 0;
        i = utf8_decode_next((const uint8_t *)utf8, slen, i, &cp);
        if (decompose_cp(&buf, cp, compat) != 0) {
            free(buf.data);
            if (owned) free((void *)utf8);
            npl_primitive_error("string-normalize", "out of memory", npl_false());
        }
    }
    if (owned) free((void *)utf8);

    canonical_order(buf.data, buf.len);
    if (compose) {
        buf.len = canonical_compose(buf.data, buf.len);
    }

    uint8_t *out = (uint8_t *)malloc(buf.len * 4 + 1);
    if (!out) {
        free(buf.data);
        npl_primitive_error("string-normalize", "out of memory", npl_false());
    }
    size_t olen = 0;
    for (size_t k = 0; k < buf.len; k++) {
        olen += utf8_encode_cp(buf.data[k], out + olen);
    }
    free(buf.data);
    NplVal res = npl_string_from_utf8(out, olen, BOX_STRING);
    free(out);
    return res;
}

NplVal npl_unicode_gc_index(NplVal cp_val) {
    if (!npl_is_fixnum(cp_val)) return npl_fixnum(0);
    int64_t cp = npl_fixnum_value(cp_val);
    if (cp < 0 || cp > 0x10FFFF) return npl_fixnum(0);
    return npl_fixnum((int64_t)lookup_range(NPL_GC_RANGES, ARR_LEN(NPL_GC_RANGES), (uint32_t)cp));
}

NplVal npl_unicode_bidi_index(NplVal cp_val) {
    if (!npl_is_fixnum(cp_val)) return npl_fixnum(0);
    int64_t cp = npl_fixnum_value(cp_val);
    if (cp < 0 || cp > 0x10FFFF) return npl_fixnum(0);
    return npl_fixnum((int64_t)lookup_range(NPL_BIDI_RANGES, ARR_LEN(NPL_BIDI_RANGES), (uint32_t)cp));
}

NplVal npl_unicode_ccc(NplVal cp_val) {
    if (!npl_is_fixnum(cp_val)) return npl_fixnum(0);
    int64_t cp = npl_fixnum_value(cp_val);
    if (cp < 0 || cp > 0x10FFFF) return npl_fixnum(0);
    return npl_fixnum((int64_t)lookup_ccc((uint32_t)cp));
}

NplVal npl_unicode_version(NplVal ignored) {
    (void)ignored;
    return npl_string_from_utf8((const uint8_t *)NPL_UNICODE_VERSION,
                                strlen(NPL_UNICODE_VERSION), BOX_STRING);
}

/* UTS #46 non-transitional mapping (Unicode 15.1.0 IdnaMappingTable.txt).
 * Returns mapped string, or #f if any disallowed code point is present. */
NplVal npl_unicode_uts46_map(NplVal str_val) {
    if (!npl_is_ptr(str_val) || npl_header(str_val)->tag != BOX_STRING)
        npl_primitive_error("uts46-map", "expected string", str_val);
    size_t slen = 0;
    int owned = 0;
    const char *utf8 = npl_string_utf8((const NplString *)npl_header(str_val), &slen, &owned);
    if (slen == 0) {
        if (owned) free((void *)utf8);
        return npl_string_from_utf8((const uint8_t *)"", 0, BOX_STRING);
    }

    CpBuf buf = {0};
    size_t i = 0;
    int disallowed = 0;
    while (i < slen) {
        uint32_t cp = 0;
        i = utf8_decode_next((const uint8_t *)utf8, slen, i, &cp);
        uint8_t st = lookup_range(NPL_UTS46_STATUS_RANGES,
                                  ARR_LEN(NPL_UTS46_STATUS_RANGES), cp);
        if (st == NPL_UTS46_VALID) {
            if (cpbuf_push(&buf, cp) != 0) {
                free(buf.data);
                if (owned) free((void *)utf8);
                npl_primitive_error("uts46-map", "out of memory", npl_false());
            }
        } else if (st == NPL_UTS46_IGNORED) {
            /* drop */
        } else if (st == NPL_UTS46_MAPPED) {
            const NplDecompEntry *e = lookup_decomp_tbl(
                NPL_UTS46_MAP_TABLE, ARR_LEN(NPL_UTS46_MAP_TABLE), cp);
            if (e) {
                for (uint8_t k = 0; k < e->len; k++) {
                    if (cpbuf_push(&buf, NPL_UTS46_MAP_POOL[e->off + k]) != 0) {
                        free(buf.data);
                        if (owned) free((void *)utf8);
                        npl_primitive_error("uts46-map", "out of memory", npl_false());
                    }
                }
            }
        } else {
            disallowed = 1;
            break;
        }
    }
    if (owned) free((void *)utf8);
    if (disallowed) {
        free(buf.data);
        return npl_false();
    }

    uint8_t *out = (uint8_t *)malloc(buf.len * 4 + 1);
    if (!out) {
        free(buf.data);
        npl_primitive_error("uts46-map", "out of memory", npl_false());
    }
    size_t olen = 0;
    for (size_t k = 0; k < buf.len; k++) {
        olen += utf8_encode_cp(buf.data[k], out + olen);
    }
    free(buf.data);
    NplVal res = npl_string_from_utf8(out, olen, BOX_STRING);
    free(out);
    return res;
}

NplVal npl_unicode_joining_type(NplVal cp_val) {
    if (!npl_is_fixnum(cp_val)) return npl_fixnum(0);
    int64_t cp = npl_fixnum_value(cp_val);
    if (cp < 0 || cp > 0x10FFFF) return npl_fixnum(0);
    return npl_fixnum((int64_t)lookup_range(
        NPL_JOINING_TYPE_RANGES, ARR_LEN(NPL_JOINING_TYPE_RANGES), (uint32_t)cp));
}
