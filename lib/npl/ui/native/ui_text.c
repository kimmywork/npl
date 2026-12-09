/*
 * ui_text.c — Dynamic shelf-packed GPU Glyph Atlas + cross-platform text
 * shaping & rasterization:
 *   - Windows: Win32 GDI GetGlyphOutlineW (GGO_GRAY8_BITMAP, full Unicode/CJK)
 *   - Linux:   Fontconfig + FreeType2 (+ optional HarfBuzz)
 *   - macOS:   CoreText + CoreGraphics
 */

#include "ui_internal.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#elif defined(__APPLE__)
#include <CoreGraphics/CoreGraphics.h>
#include <CoreText/CoreText.h>
#elif defined(__linux__) && defined(NPL_UI_HAS_FREETYPE)
#include <fontconfig/fontconfig.h>
#include <ft2build.h>
#include FT_FREETYPE_H
#endif

#define ATLAS_SIZE 1024
#define GLYPH_CACHE_CAP 4096

typedef struct {
    uint64_t key;
    int used;
    float u0, v0, u1, v1;
    float bw, bh;
    float bearing_x, bearing_y;
    float advance;
    uint32_t is_color;
} AtlasGlyph;

typedef struct {
    uint8_t *pixels; /* ATLAS_SIZE * ATLAS_SIZE * 4 (RGBA8) */
    uint32_t shelf_x;
    uint32_t shelf_y;
    uint32_t shelf_h;
    int dirty;
    AtlasGlyph cache[GLYPH_CACHE_CAP];
    int initialized;
#ifdef _WIN32
    HDC hdc;
#elif defined(__linux__) && defined(NPL_UI_HAS_FREETYPE)
    FT_Library ft;
    FT_Face ft_face;
    FT_Face ft_cjk_face;
#endif
} TextAtlasState;

static TextAtlasState g_atlas;

static uint64_t make_glyph_key(uint32_t cp, int px_size, int weight)
{
    return ((uint64_t)cp << 20) | ((uint64_t)(px_size & 0x3FF) << 10) |
           ((uint64_t)(weight & 0x3FF));
}

static uint32_t hash_key(uint64_t k)
{
    k ^= k >> 33;
    k *= 0xff51afd7ed558ccdULL;
    k ^= k >> 33;
    return (uint32_t)(k & (GLYPH_CACHE_CAP - 1));
}

static void atlas_reset_shelf(void)
{
    memset(g_atlas.pixels, 0, (size_t)ATLAS_SIZE * ATLAS_SIZE * 4);
    memset(g_atlas.cache, 0, sizeof(g_atlas.cache));
    g_atlas.shelf_x = 1;
    g_atlas.shelf_y = 1;
    g_atlas.shelf_h = 0;
    g_atlas.dirty = 1;
}

static int atlas_ensure_init(void)
{
    if (g_atlas.initialized) return 0;
    g_atlas.pixels = (uint8_t *)calloc((size_t)ATLAS_SIZE * ATLAS_SIZE, 4);
    if (!g_atlas.pixels) return -1;
    g_atlas.shelf_x = 1;
    g_atlas.shelf_y = 1;
    g_atlas.dirty = 1;
#ifdef _WIN32
    g_atlas.hdc = CreateCompatibleDC(NULL);
#elif defined(__linux__) && defined(NPL_UI_HAS_FREETYPE)
    if (FT_Init_FreeType(&g_atlas.ft) == 0) {
        FcConfig *cfg = FcInitLoadConfigAndFonts();
        if (cfg) {
            FcPattern *pat = FcNameParse((const FcChar8 *)"sans-serif");
            FcConfigSubstitute(cfg, pat, FcMatchPattern);
            FcDefaultSubstitute(pat);
            FcResult res;
            FcPattern *match = FcFontMatch(cfg, pat, &res);
            if (match) {
                FcChar8 *file = NULL;
                if (FcPatternGetString(match, FC_FILE, 0, &file) == FcResultMatch && file) {
                    FT_New_Face(g_atlas.ft, (const char *)file, 0, &g_atlas.ft_face);
                }
                FcPatternDestroy(match);
            }
            FcPatternDestroy(pat);
            FcConfigDestroy(cfg);
        }
    }
#endif
    g_atlas.initialized = 1;
    return 0;
}

static int atlas_pack_alpha(const uint8_t *alpha_buf, uint32_t w, uint32_t h,
                            uint32_t stride, float *u0, float *v0,
                            float *u1, float *v1)
{
    uint32_t x, y;
    if (w == 0 || h == 0) {
        *u0 = *v0 = *u1 = *v1 = 0.0f;
        return 0;
    }
    if (g_atlas.shelf_x + w + 1 >= ATLAS_SIZE) {
        g_atlas.shelf_x = 1;
        g_atlas.shelf_y += g_atlas.shelf_h + 1;
        g_atlas.shelf_h = 0;
    }
    if (g_atlas.shelf_y + h + 1 >= ATLAS_SIZE) {
        atlas_reset_shelf();
    }
    for (y = 0; y < h; y++) {
        for (x = 0; x < w; x++) {
            uint8_t a = alpha_buf[y * stride + x];
            size_t dst = ((size_t)(g_atlas.shelf_y + y) * ATLAS_SIZE +
                          (g_atlas.shelf_x + x)) * 4;
            g_atlas.pixels[dst + 0] = 255;
            g_atlas.pixels[dst + 1] = 255;
            g_atlas.pixels[dst + 2] = 255;
            g_atlas.pixels[dst + 3] = a;
        }
    }
    *u0 = (float)g_atlas.shelf_x / (float)ATLAS_SIZE;
    *v0 = (float)g_atlas.shelf_y / (float)ATLAS_SIZE;
    *u1 = (float)(g_atlas.shelf_x + w) / (float)ATLAS_SIZE;
    *v1 = (float)(g_atlas.shelf_y + h) / (float)ATLAS_SIZE;

    g_atlas.shelf_x += w + 1;
    if (h > g_atlas.shelf_h) g_atlas.shelf_h = h;
    g_atlas.dirty = 1;
    return 0;
}

static void rasterize_fallback_glyph(uint32_t cp, int px_size, AtlasGlyph *out)
{
    uint32_t w = (uint32_t)(px_size * 0.55f);
    uint32_t h = (uint32_t)(px_size * 0.72f);
    if (w < 4) w = 4;
    if (h < 6) h = 6;
    out->advance = (float)px_size * (cp > 0x2E80 ? 1.0f : 0.6f);
    if (cp == ' ' || cp == '\t') {
        out->bw = 0; out->bh = 0;
        return;
    }
    {
        uint8_t *buf = (uint8_t *)calloc((size_t)w * h, 1);
        uint32_t x, y;
        if (!buf) return;
        for (y = 0; y < h; y++) {
            for (x = 0; x < w; x++) {
                if (x == 0 || y == 0 || x == w - 1 || y == h - 1) {
                    buf[y * w + x] = 220;
                }
            }
        }
        atlas_pack_alpha(buf, w, h, w, &out->u0, &out->v0, &out->u1, &out->v1);
        free(buf);
        out->bw = (float)w;
        out->bh = (float)h;
        out->bearing_x = 1.0f;
        out->bearing_y = (float)h;
    }
}

static const AtlasGlyph *get_or_rasterize_glyph(uint32_t cp, int px_size, int weight)
{
    uint64_t key;
    uint32_t slot, i;
    AtlasGlyph *entry = NULL;

    if (atlas_ensure_init() != 0) return NULL;
    if (px_size < 6) px_size = 6;
    if (px_size > 128) px_size = 128;

    key = make_glyph_key(cp, px_size, weight);
    slot = hash_key(key);
    for (i = 0; i < 16; i++) {
        uint32_t idx = (slot + i) & (GLYPH_CACHE_CAP - 1);
        if (g_atlas.cache[idx].used && g_atlas.cache[idx].key == key) {
            return &g_atlas.cache[idx];
        }
        if (!g_atlas.cache[idx].used && !entry) {
            entry = &g_atlas.cache[idx];
            break;
        }
    }
    if (!entry) entry = &g_atlas.cache[slot];
    memset(entry, 0, sizeof(*entry));
    entry->key = key;
    entry->used = 1;

#ifdef _WIN32
    if (g_atlas.hdc) {
        const wchar_t *face = (cp >= 0x2E80) ? L"Microsoft YaHei UI" : L"Segoe UI";
        HFONT hfont = CreateFontW(
            -px_size, 0, 0, 0, weight >= 600 ? FW_BOLD : FW_NORMAL,
            FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_TT_PRECIS,
            CLIP_DEFAULT_PRECIS, ANTIALIASED_QUALITY,
            DEFAULT_PITCH | FF_DONTCARE, face);
        HGDIOBJ old = SelectObject(g_atlas.hdc, hfont);
        GLYPHMETRICS gm;
        MAT2 mat;
        DWORD sz;
        memset(&mat, 0, sizeof(mat));
        mat.eM11.value = 1;
        mat.eM22.value = 1;
        memset(&gm, 0, sizeof(gm));
        sz = GetGlyphOutlineW(g_atlas.hdc, (UINT)cp, GGO_GRAY8_BITMAP,
                              &gm, 0, NULL, &mat);
        if (sz != GDI_ERROR) {
            entry->advance = (float)gm.gmCellIncX;
            entry->bearing_x = (float)gm.gmptGlyphOrigin.x;
            entry->bearing_y = (float)gm.gmptGlyphOrigin.y;
            if (sz > 0 && gm.gmBlackBoxX > 0 && gm.gmBlackBoxY > 0) {
                uint8_t *raw = (uint8_t *)malloc(sz);
                if (raw) {
                    DWORD stride = (gm.gmBlackBoxX + 3u) & ~3u;
                    uint32_t y, x;
                    GetGlyphOutlineW(g_atlas.hdc, (UINT)cp, GGO_GRAY8_BITMAP,
                                     &gm, sz, raw, &mat);
                    for (y = 0; y < gm.gmBlackBoxY; y++) {
                        for (x = 0; x < gm.gmBlackBoxX; x++) {
                            uint32_t v = raw[y * stride + x];
                            raw[y * stride + x] = (uint8_t)(v >= 64 ? 255 : (v * 255) / 64);
                        }
                    }
                    atlas_pack_alpha(raw, gm.gmBlackBoxX, gm.gmBlackBoxY, stride,
                                     &entry->u0, &entry->v0, &entry->u1, &entry->v1);
                    entry->bw = (float)gm.gmBlackBoxX;
                    entry->bh = (float)gm.gmBlackBoxY;
                    free(raw);
                }
            }
            SelectObject(g_atlas.hdc, old);
            DeleteObject(hfont);
            return entry;
        }
        SelectObject(g_atlas.hdc, old);
        DeleteObject(hfont);
    }
#elif defined(__linux__) && defined(NPL_UI_HAS_FREETYPE)
    if (g_atlas.ft_face) {
        FT_Set_Pixel_Sizes(g_atlas.ft_face, 0, (FT_UInt)px_size);
        if (FT_Load_Char(g_atlas.ft_face, cp, FT_LOAD_RENDER) == 0) {
            FT_GlyphSlot gs = g_atlas.ft_face->glyph;
            entry->advance = (float)(gs->advance.x >> 6);
            entry->bearing_x = (float)gs->bitmap_left;
            entry->bearing_y = (float)gs->bitmap_top;
            entry->bw = (float)gs->bitmap.width;
            entry->bh = (float)gs->bitmap.rows;
            if (gs->bitmap.width > 0 && gs->bitmap.rows > 0 && gs->bitmap.buffer) {
                atlas_pack_alpha(gs->bitmap.buffer, gs->bitmap.width, gs->bitmap.rows,
                                 (uint32_t)abs(gs->bitmap.pitch),
                                 &entry->u0, &entry->v0, &entry->u1, &entry->v1);
            }
            return entry;
        }
    }
#elif defined(__APPLE__)
    {
        CTFontRef font = CTFontCreateWithName(
            weight >= 600 ? CFSTR("HelveticaNeue-Bold") : CFSTR("HelveticaNeue"),
            (CGFloat)px_size, NULL);
        if (font) {
            UniChar ch = (UniChar)(cp & 0xFFFF);
            CGGlyph glyph = 0;
            if (CTFontGetGlyphsForCharacters(font, &ch, &glyph, 1)) {
                CGSize adv;
                CGRect bbox;
                uint32_t w, h;
                CTFontGetAdvancesForGlyphs(font, kCTFontOrientationHorizontal, &glyph, &adv, 1);
                CTFontGetBoundingRectsForGlyphs(font, kCTFontOrientationHorizontal, &glyph, &bbox, 1);
                entry->advance = (float)adv.width;
                w = (uint32_t)ceil(bbox.size.width) + 2;
                h = (uint32_t)ceil(bbox.size.height) + 2;
                entry->bearing_x = (float)floor(bbox.origin.x);
                entry->bearing_y = (float)ceil(bbox.origin.y + bbox.size.height);
                if (w > 2 && h > 2 && w < 256 && h < 256) {
                    uint8_t *buf = (uint8_t *)calloc((size_t)w * h, 1);
                    if (buf) {
                        CGColorSpaceRef cs = CGColorSpaceCreateDeviceGray();
                        CGContextRef cg = CGBitmapContextCreate(
                            buf, w, h, 8, w, cs, kCGImageAlphaNone);
                        if (cg) {
                            CGPoint pt = CGPointMake(-floor(bbox.origin.x) + 1.0,
                                                     -floor(bbox.origin.y) + 1.0);
                            CGContextSetGrayFillColor(cg, 1.0, 1.0);
                            CTFontDrawGlyphs(font, &glyph, &pt, 1, cg);
                            CGContextRelease(cg);
                        }
                        CGColorSpaceRelease(cs);
                        atlas_pack_alpha(buf, w, h, w,
                                         &entry->u0, &entry->v0, &entry->u1, &entry->v1);
                        entry->bw = (float)w;
                        entry->bh = (float)h;
                        free(buf);
                    }
                }
                CFRelease(font);
                return entry;
            }
            CFRelease(font);
        }
    }
#endif

    rasterize_fallback_glyph(cp, px_size, entry);
    return entry;
}

static size_t next_utf8_cp(const char *s, size_t len, size_t pos, uint32_t *out_cp)
{
    unsigned char c0;
    if (pos >= len) { *out_cp = 0; return pos; }
    c0 = (unsigned char)s[pos];
    if (c0 < 0x80) {
        *out_cp = c0;
        return pos + 1;
    }
    if ((c0 & 0xE0) == 0xC0 && pos + 1 < len) {
        *out_cp = ((uint32_t)(c0 & 0x1F) << 6) | ((uint32_t)(s[pos + 1] & 0x3F));
        return pos + 2;
    }
    if ((c0 & 0xF0) == 0xE0 && pos + 2 < len) {
        *out_cp = ((uint32_t)(c0 & 0x0F) << 12) |
                  ((uint32_t)(s[pos + 1] & 0x3F) << 6) |
                  ((uint32_t)(s[pos + 2] & 0x3F));
        return pos + 3;
    }
    if ((c0 & 0xF8) == 0xF0 && pos + 3 < len) {
        *out_cp = ((uint32_t)(c0 & 0x07) << 18) |
                  ((uint32_t)(s[pos + 1] & 0x3F) << 12) |
                  ((uint32_t)(s[pos + 2] & 0x3F) << 6) |
                  ((uint32_t)(s[pos + 3] & 0x3F));
        return pos + 4;
    }
    *out_cp = 0xFFFD;
    return pos + 1;
}

int npl_ui_text_measure_utf8(const char *utf8, size_t len, float font_size,
                             int weight, float max_width,
                             NplUiTextMetrics *out_metrics)
{
    int px = (int)roundf(font_size > 0.0f ? font_size : 14.0f);
    float line_h = (float)px * 1.35f;
    float cur_x = 0.0f;
    float max_x = 0.0f;
    int lines = 1;
    size_t pos = 0;

    if (!out_metrics) return -1;
    while (pos < len) {
        uint32_t cp = 0;
        pos = next_utf8_cp(utf8, len, pos, &cp);
        if (cp == '\n') {
            if (cur_x > max_x) max_x = cur_x;
            cur_x = 0.0f;
            lines++;
            continue;
        }
        if (cp == '\r') continue;
        {
            const AtlasGlyph *g = get_or_rasterize_glyph(cp, px, weight);
            float adv = g ? g->advance : (float)px * 0.6f;
            if (max_width > 0.0f && cur_x > 0.0f && cur_x + adv > max_width) {
                if (cur_x > max_x) max_x = cur_x;
                cur_x = 0.0f;
                lines++;
            }
            cur_x += adv;
        }
    }
    if (cur_x > max_x) max_x = cur_x;
    out_metrics->width = max_x;
    out_metrics->height = line_h * (float)lines;
    out_metrics->ascent = (float)px * 0.82f;
    out_metrics->descent = (float)px * 0.22f;
    return 0;
}

/* Output per glyph: 32 bytes (8 floats: x, y, w, h, u0, v0, u1, v1) */
int npl_ui_text_shape_utf8(const char *utf8, size_t len, float font_size,
                           int weight, float max_width,
                           uint8_t *out_glyphs, size_t out_cap,
                           uint32_t *out_count)
{
    int px = (int)roundf(font_size > 0.0f ? font_size : 14.0f);
    float line_h = (float)px * 1.35f;
    float ascent = (float)px * 0.82f;
    float cur_x = 0.0f;
    float cur_y = 0.0f;
    size_t pos = 0;
    uint32_t count = 0;
    uint32_t max_glyphs = (uint32_t)(out_cap / 32);

    if (out_count) *out_count = 0;
    if (!utf8 || !out_glyphs) return -1;

    while (pos < len) {
        uint32_t cp = 0;
        pos = next_utf8_cp(utf8, len, pos, &cp);
        if (cp == '\n') {
            cur_x = 0.0f;
            cur_y += line_h;
            continue;
        }
        if (cp == '\r') continue;
        {
            const AtlasGlyph *g = get_or_rasterize_glyph(cp, px, weight);
            if (!g) continue;
            if (max_width > 0.0f && cur_x > 0.0f && cur_x + g->advance > max_width) {
                cur_x = 0.0f;
                cur_y += line_h;
            }
            if (g->bw > 0.0f && g->bh > 0.0f && count < max_glyphs) {
                float rec[8];
                rec[0] = cur_x + g->bearing_x;
                rec[1] = cur_y + ascent - g->bearing_y;
                rec[2] = g->bw;
                rec[3] = g->bh;
                rec[4] = g->u0;
                rec[5] = g->v0;
                rec[6] = g->u1;
                rec[7] = g->v1;
                memcpy(out_glyphs + (size_t)count * 32, rec, 32);
                count++;
            }
            cur_x += g->advance;
        }
    }

    if (out_count) *out_count = count;
    return (int)count;
}

int npl_ui_text_sync_atlas(NplUiGpuContext *gpu,
                           const NplUiGpuBackend *backend)
{
    if (!gpu || !backend || !backend->upload_atlas) return 0;
    if (!g_atlas.initialized || !g_atlas.dirty) return 0;
    if (backend->upload_atlas(gpu, g_atlas.pixels, ATLAS_SIZE, ATLAS_SIZE) == 0) {
        g_atlas.dirty = 0;
        return 0;
    }
    return -1;
}
