/*
 * ui_text_cache.c — small LRU for logical text measurement.
 *
 * Layout only measures nodes whose text/layout props changed, but tests and
 * component code also re-measure the same string at the same width.  Caching
 * the result keeps repeated measure calls allocation-free and makes the
 * "only the changed text node was measured" regression observable through
 * the miss counter.
 */

#include "ui_internal.h"

#include <stdlib.h>
#include <string.h>

#define MEASURE_CACHE_CAP 128

typedef struct {
    int used;
    char *text;
    size_t len;
    int weight;
    int family;
    float font_size;
    float max_width;
    float scale;
    NplUiTextMetrics metrics;
} MeasureCacheEntry;

static MeasureCacheEntry g_measure_cache[MEASURE_CACHE_CAP];
static uint32_t g_measure_next;
static int g_measure_count;

static uint32_t measure_hash(const char *text, size_t len, float fs,
                             int weight, int family, float maxw, float scale)
{
    uint32_t h = 2166136261u;
    size_t i;
    uint32_t bits;
    for (i = 0; i < len; i++) {
        h ^= (uint8_t)text[i];
        h *= 16777619u;
    }
    memcpy(&bits, &fs, 4); h = (h ^ bits) * 16777619u;
    memcpy(&bits, &maxw, 4); h = (h ^ bits) * 16777619u;
    memcpy(&bits, &scale, 4); h = (h ^ bits) * 16777619u;
    h = (h ^ (uint32_t)weight) * 16777619u;
    h = (h ^ (uint32_t)family) * 16777619u;
    return h;
}

static int measure_matches(const MeasureCacheEntry *e, const char *text,
                           size_t len, float fs, int weight, int family,
                           float maxw, float scale)
{
    return e->used && e->len == len && e->weight == weight &&
           e->family == family &&
           e->font_size == fs && e->max_width == maxw && e->scale == scale &&
           (len == 0 || memcmp(e->text, text, len) == 0);
}

int npl_ui_text_measure_utf8(const char *utf8, size_t len, float font_size,
                             int weight, float max_width, float scale,
                             int family, NplUiTextMetrics *out_metrics)
{
    uint32_t slot, i;
    int rc;
    if (!out_metrics) return -1;
    if (!utf8) len = 0;
    slot = measure_hash(utf8, len, font_size, weight, family, max_width, scale) %
           MEASURE_CACHE_CAP;
    for (i = 0; i < MEASURE_CACHE_CAP; i++) {
        MeasureCacheEntry *e = &g_measure_cache[(slot + i) % MEASURE_CACHE_CAP];
        if (measure_matches(e, utf8, len, font_size, weight, family, max_width, scale)) {
            *out_metrics = e->metrics;
            return 0;
        }
    }
    rc = npl_ui_text_measure_uncached(utf8, len, font_size, weight,
                                      max_width, scale, family, out_metrics);
    if (rc == 0) {
        MeasureCacheEntry *e = &g_measure_cache[g_measure_next++ %
                                                MEASURE_CACHE_CAP];
        char *copy = (char *)malloc(len ? len : 1);
        g_measure_count++;
        if (copy) {
            if (len) memcpy(copy, utf8, len);
            free(e->text);
            e->text = copy;
            e->len = len;
            e->weight = weight;
            e->family = family;
            e->font_size = font_size;
            e->max_width = max_width;
            e->scale = scale;
            e->metrics = *out_metrics;
            e->used = 1;
        }
    }
    return rc;
}

int npl_ui_text_measure_count(void)
{
    return g_measure_count;
}
