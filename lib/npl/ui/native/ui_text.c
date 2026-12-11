/*
 * ui_text.c — Dynamic shelf-packed GPU Glyph Atlas + cross-platform text
 * shaping & rasterization:
 *   - Windows: Win32 GDI GetGlyphOutlineW (GGO_GRAY8_BITMAP, full Unicode/CJK)
 *   - Linux:   Fontconfig + FreeType2 (with a CJK fallback face)
 *   - macOS:   CoreText + CoreGraphics (system UI font + cascade fallback)
 *
 * Font sizes are logical pixels.  The atlas is rasterized at the physical
 * pixel size (logical * scale) so Retina/HiDPI text stays sharp; metrics and
 * glyph rectangles returned to Scheme are logical pixels again.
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

#define ATLAS_SIZE 2048
#define GLYPH_CACHE_CAP 4096
#define FONT_METRIC_CACHE_CAP 64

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
    int used;
    int px_size;
    int weight;
    int family;
    float ascent;
    float descent;
} FontMetricsEntry;


typedef struct {
    uint8_t *pixels; /* ATLAS_SIZE * ATLAS_SIZE * 4 (RGBA8) */
    uint32_t shelf_x;
    uint32_t shelf_y;
    uint32_t shelf_h;
    int dirty;
    int frame_active;
    int pending_reset;
    AtlasGlyph cache[GLYPH_CACHE_CAP];
    FontMetricsEntry metrics[FONT_METRIC_CACHE_CAP];
    int initialized;
#ifdef _WIN32
    HDC hdc;
#elif defined(__linux__) && defined(NPL_UI_HAS_FREETYPE)
    FT_Library ft;
    FT_Face ft_face;
    FT_Face ft_cjk_face;
    FT_Face ft_mono_face;
#endif
} TextAtlasState;

static TextAtlasState g_atlas;

static uint64_t make_glyph_key(uint32_t cp, int px_size, int weight,
                               int family)
{
    return ((uint64_t)(family & 3) << 60) | ((uint64_t)cp << 20) |
           ((uint64_t)(px_size & 0x3FF) << 10) |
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
    g_atlas.pending_reset = 0;
}

#ifdef __linux__
static int linux_load_face(const char *pattern, FT_Face *out)
{
    FcConfig *cfg = FcInitLoadConfigAndFonts();
    FcPattern *pat;
    FcPattern *match;
    FcResult res;
    FcChar8 *file = NULL;
    int loaded = 0;

    *out = NULL;
    if (!cfg) return 0;
    pat = FcNameParse((const FcChar8 *)pattern);
    if (!pat) {
        FcConfigDestroy(cfg);
        return 0;
    }
    FcConfigSubstitute(cfg, pat, FcMatchPattern);
    FcDefaultSubstitute(pat);
    match = FcFontMatch(cfg, pat, &res);
    if (match) {
        if (FcPatternGetString(match, FC_FILE, 0, &file) == FcResultMatch &&
            file && FT_New_Face(g_atlas.ft, (const char *)file, 0, out) == 0) {
            loaded = 1;
        }
        FcPatternDestroy(match);
    }
    FcPatternDestroy(pat);
    FcConfigDestroy(cfg);
    return loaded;
}
#endif

static int atlas_ensure_init(void)
{
    if (g_atlas.initialized) return 0;
    g_atlas.pixels = (uint8_t *)calloc((size_t)ATLAS_SIZE * ATLAS_SIZE, 4);
    if (!g_atlas.pixels) return -1;
    g_atlas.shelf_x = 1;
    g_atlas.shelf_y = 1;
    g_atlas.dirty = 1;
    g_atlas.frame_active = 0;
    g_atlas.pending_reset = 0;
#ifdef _WIN32
    g_atlas.hdc = CreateCompatibleDC(NULL);
#elif defined(__linux__) && defined(NPL_UI_HAS_FREETYPE)
    if (FT_Init_FreeType(&g_atlas.ft) == 0) {
        linux_load_face("sans-serif", &g_atlas.ft_face);
        if (!linux_load_face("Noto Sans CJK SC", &g_atlas.ft_cjk_face)) {
            linux_load_face("sans-serif:lang=zh-cn", &g_atlas.ft_cjk_face);
        }
        linux_load_face("monospace", &g_atlas.ft_mono_face);
    }
#endif
    g_atlas.initialized = 1;
    return 0;
}

void npl_ui_text_frame_begin(void)
{
    if (atlas_ensure_init() != 0) return;
    if (g_atlas.pending_reset) {
        atlas_reset_shelf();
    }
    g_atlas.frame_active = 1;
}

void npl_ui_text_frame_end(void)
{
    g_atlas.frame_active = 0;
}

/* Returns 1 when the glyph was packed, 0 when the atlas needs a safe reset. */
static int atlas_pack_alpha(const uint8_t *alpha_buf, uint32_t w, uint32_t h,
                            uint32_t stride, float *u0, float *v0,
                            float *u1, float *v1)
{
    uint32_t x, y;
    *u0 = *v0 = *u1 = *v1 = 0.0f;
    if (w == 0 || h == 0) return 1;
    if (g_atlas.shelf_x + w + 1 >= ATLAS_SIZE) {
        g_atlas.shelf_x = 1;
        g_atlas.shelf_y += g_atlas.shelf_h + 1;
        g_atlas.shelf_h = 0;
    }
    if (g_atlas.shelf_y + h + 1 >= ATLAS_SIZE) {
        if (g_atlas.frame_active) {
            /* Never invalidate UVs already emitted into the current frame. */
            g_atlas.pending_reset = 1;
            return 0;
        }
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
    return 1;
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
        if (atlas_pack_alpha(buf, w, h, w,
                             &out->u0, &out->v0, &out->u1, &out->v1)) {
            out->bw = (float)w;
            out->bh = (float)h;
        }
        free(buf);
        out->bearing_x = 1.0f;
        out->bearing_y = (float)h;
    }
}

#ifdef __APPLE__
static CTFontRef mac_make_base_font(int px_size, int weight, int family)
{
    CTFontUIFontType type = family == 1 ? kCTFontUIFontUserFixedPitch
                                        : (weight >= 600 ? kCTFontUIFontEmphasizedSystem
                                                         : kCTFontUIFontSystem);
    CTFontRef font = CTFontCreateUIFontForLanguage(type, (CGFloat)px_size, NULL);
    if (!font) {
        font = CTFontCreateWithName(
            weight >= 600 ? CFSTR("HelveticaNeue-Bold") : CFSTR("HelveticaNeue"),
            (CGFloat)px_size, NULL);
    }
    return font;
}

static CFStringRef mac_string_for_cp(uint32_t cp, UniChar *chars,
                                     CFIndex *char_count)
{
    if (cp <= 0xFFFF) {
        chars[0] = (UniChar)cp;
        *char_count = 1;
    } else {
        uint32_t v = cp - 0x10000;
        chars[0] = (UniChar)(0xD800 + (v >> 10));
        chars[1] = (UniChar)(0xDC00 + (v & 0x3FF));
        *char_count = 2;
    }
    return CFStringCreateWithCharacters(kCFAllocatorDefault, chars, *char_count);
}

/* Returns a font that has a glyph for cp.  The caller owns the font. */
static CTFontRef mac_glyph_font(uint32_t cp, int px_size, int weight,
                                int family, CGGlyph *out_glyph)
{
    UniChar chars[2];
    CFIndex count = 0;
    CFStringRef str = mac_string_for_cp(cp, chars, &count);
    CTFontRef base;
    CGGlyph glyph = 0;

    if (!str) return NULL;
    base = mac_make_base_font(px_size, weight, family);
    if (!base) {
        CFRelease(str);
        return NULL;
    }
    if (CTFontGetGlyphsForCharacters(base, chars, &glyph, count) && glyph != 0) {
        CFRelease(str);
        *out_glyph = glyph;
        return base;
    }
    {
        CTFontRef fallback = CTFontCreateForString(
            base, str, CFRangeMake(0, CFStringGetLength(str)));
        CFRelease(base);
        if (fallback) {
            if (CTFontGetGlyphsForCharacters(fallback, chars, &glyph, count) &&
                glyph != 0) {
                CFRelease(str);
                *out_glyph = glyph;
                return fallback;
            }
            CFRelease(fallback);
        }
    }
    CFRelease(str);
    return NULL;
}
#endif

static int get_font_metrics(int px_size, int weight, int family,
                            float *out_ascent, float *out_descent)
{
    uint32_t i;
    uint32_t slot = hash_key(make_glyph_key(0, px_size, weight, family)) %
                    FONT_METRIC_CACHE_CAP;

    for (i = 0; i < FONT_METRIC_CACHE_CAP; i++) {
        FontMetricsEntry *m = &g_atlas.metrics[(slot + i) % FONT_METRIC_CACHE_CAP];
        if (m->used && m->px_size == px_size && m->weight == weight &&
            m->family == family) {
            *out_ascent = m->ascent;
            *out_descent = m->descent;
            return 0;
        }
        if (!m->used) {
            m->used = 1;
            m->px_size = px_size;
            m->weight = weight;
            m->family = family;
            m->ascent = (float)px_size * 0.82f;
            m->descent = (float)px_size * 0.22f;
#ifdef _WIN32
            {
                HDC dc = GetDC(NULL);
                if (dc) {
                    const wchar_t *face = family == 1 ? L"Consolas" : L"Segoe UI";
                    HFONT hfont = CreateFontW(
                        -px_size, 0, 0, 0, weight >= 600 ? FW_BOLD : FW_NORMAL,
                        FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_TT_PRECIS,
                        CLIP_DEFAULT_PRECIS, ANTIALIASED_QUALITY,
                        DEFAULT_PITCH | FF_DONTCARE, face);
                    HGDIOBJ old = SelectObject(dc, hfont);
                    TEXTMETRICW tm;
                    if (GetTextMetricsW(dc, &tm)) {
                        m->ascent = (float)tm.tmAscent;
                        m->descent = (float)tm.tmDescent;
                    }
                    SelectObject(dc, old);
                    DeleteObject(hfont);
                    ReleaseDC(NULL, dc);
                }
            }
#elif defined(__linux__) && defined(NPL_UI_HAS_FREETYPE)
            {
              FT_Face face = (family == 1 && g_atlas.ft_mono_face)
                                 ? g_atlas.ft_mono_face : g_atlas.ft_face;
              if (face && FT_Set_Pixel_Sizes(face, 0, (FT_UInt)px_size) == 0) {
                float asc = (float)(face->size->metrics.ascender >> 6);
                float desc = (float)(face->size->metrics.descender >> 6);
                if (desc < 0.0f) desc = -desc;
                if (asc > 0.0f) m->ascent = asc;
                if (desc > 0.0f) m->descent = desc;
              }
            }
#elif defined(__APPLE__)
            {
                CTFontRef font = mac_make_base_font(px_size, weight, family);
                if (font) {
                    m->ascent = (float)CTFontGetAscent(font);
                    m->descent = (float)CTFontGetDescent(font);
                    CFRelease(font);
                }
            }
#endif
            *out_ascent = m->ascent;
            *out_descent = m->descent;
            return 0;
        }
    }
    return -1;
}

static const AtlasGlyph *get_or_rasterize_glyph(uint32_t cp, int px_size,
                                                int weight, int family)
{
    uint64_t key;
    uint32_t slot, i;
    AtlasGlyph *entry = NULL;
    int packed = 0;

    if (atlas_ensure_init() != 0) return NULL;
    if (px_size < 6) px_size = 6;
    if (px_size > 512) px_size = 512;

    key = make_glyph_key(cp, px_size, weight, family);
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
        const wchar_t *face = (cp >= 0x2E80) ? L"Microsoft YaHei UI"
                                               : (family == 1 ? L"Consolas" : L"Segoe UI");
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
                    packed = atlas_pack_alpha(raw, gm.gmBlackBoxX,
                                             gm.gmBlackBoxY, stride,
                                             &entry->u0, &entry->v0,
                                             &entry->u1, &entry->v1);
                    if (packed) {
                        entry->bw = (float)gm.gmBlackBoxX;
                        entry->bh = (float)gm.gmBlackBoxY;
                    }
                    free(raw);
                }
            } else {
                packed = 1;
            }
            SelectObject(g_atlas.hdc, old);
            DeleteObject(hfont);
            if (packed) return entry;
            return entry;
        }
        SelectObject(g_atlas.hdc, old);
        DeleteObject(hfont);
    }
#elif defined(__linux__) && defined(NPL_UI_HAS_FREETYPE)
    {
        FT_Face faces[2];
        uint32_t face_count = 0;
        uint32_t fi;
        if (family == 1 && g_atlas.ft_mono_face) {
            faces[face_count++] = g_atlas.ft_mono_face;
        } else {
            faces[face_count++] = g_atlas.ft_face;
        }
        if (g_atlas.ft_cjk_face && g_atlas.ft_cjk_face != faces[0]) {
            faces[face_count++] = g_atlas.ft_cjk_face;
        }
        /* Prefer the CJK face for CJK code points. */
        if (cp >= 0x2E80 && face_count > 1) {
            FT_Face tmp = faces[0];
            faces[0] = faces[1];
            faces[1] = tmp;
        }
        for (fi = 0; fi < face_count; fi++) {
            FT_Face face = faces[fi];
            if (!face) continue;
            FT_Set_Pixel_Sizes(face, 0, (FT_UInt)px_size);
            if (FT_Get_Char_Index(face, cp) == 0) continue;
            if (FT_Load_Char(face, cp, FT_LOAD_RENDER) == 0) {
                FT_GlyphSlot gs = face->glyph;
                entry->advance = (float)(gs->advance.x >> 6);
                entry->bearing_x = (float)gs->bitmap_left;
                entry->bearing_y = (float)gs->bitmap_top;
                if (gs->bitmap.width > 0 && gs->bitmap.rows > 0 &&
                    gs->bitmap.buffer) {
                    packed = atlas_pack_alpha(
                        gs->bitmap.buffer, gs->bitmap.width, gs->bitmap.rows,
                        (uint32_t)abs(gs->bitmap.pitch),
                        &entry->u0, &entry->v0, &entry->u1, &entry->v1);
                    if (packed) {
                        entry->bw = (float)gs->bitmap.width;
                        entry->bh = (float)gs->bitmap.rows;
                    }
                } else {
                    packed = 1;
                }
                return entry;
            }
        }
    }
#elif defined(__APPLE__)
    {
        CGGlyph glyph = 0;
        CTFontRef font = mac_glyph_font(cp, px_size, weight, family, &glyph);
        if (font) {
            CGSize adv;
            CGRect bbox;
            int bx0, by0, bx1, by1;
            uint32_t w, h;
            CTFontGetAdvancesForGlyphs(font, kCTFontOrientationHorizontal,
                                       &glyph, &adv, 1);
            CTFontGetBoundingRectsForGlyphs(font, kCTFontOrientationHorizontal,
                                            &glyph, &bbox, 1);
            entry->advance = (float)adv.width;
            bx0 = (int)floor(bbox.origin.x);
            by0 = (int)floor(bbox.origin.y);
            bx1 = (int)ceil(bbox.origin.x + bbox.size.width);
            by1 = (int)ceil(bbox.origin.y + bbox.size.height);
            w = (uint32_t)(bx1 - bx0) + 2;
            h = (uint32_t)(by1 - by0) + 2;
            /* Pad by one pixel so CoreGraphics' outline rasterization has
             * room for antialiasing; compensate in the bearing below. */
            entry->bearing_x = (float)(bx0 - 1);
            entry->bearing_y = (float)(by1 + 1);
            if (w > 2 && h > 2 && w < ATLAS_SIZE && h < ATLAS_SIZE) {
                uint8_t *buf = (uint8_t *)calloc((size_t)w * h, 1);
                if (buf) {
                    CGColorSpaceRef cs = CGColorSpaceCreateDeviceGray();
                    CGContextRef cg = CGBitmapContextCreate(
                        buf, w, h, 8, w, cs, kCGImageAlphaNone);
                    if (cg) {
                        CGPoint pt = CGPointMake((CGFloat)(1 - bx0),
                                                 (CGFloat)(1 - by0));
                        CGContextSetGrayFillColor(cg, 1.0, 1.0);
                        CTFontDrawGlyphs(font, &glyph, &pt, 1, cg);
                        CGContextRelease(cg);
                    }
                    CGColorSpaceRelease(cs);
                    packed = atlas_pack_alpha(buf, w, h, w,
                                              &entry->u0, &entry->v0,
                                              &entry->u1, &entry->v1);
                    if (packed) {
                        entry->bw = (float)w;
                        entry->bh = (float)h;
                    }
                    free(buf);
                }
            } else {
                packed = 1;
            }
            CFRelease(font);
            if (packed) return entry;
            return entry;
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

static void text_line_metrics(float font_size, int weight, float scale,
                              int family, float *out_line_h, float *out_ascent,
                              float *out_descent)
{
    int px = (int)lroundf(font_size > 0.0f ? font_size * scale : 14.0f * scale);
    float ascent, descent, line_h;
    if (px < 6) px = 6;
    if (px > 512) px = 512;
    atlas_ensure_init();
    if (get_font_metrics(px, weight, family, &ascent, &descent) != 0) {
        ascent = (float)px * 0.82f;
        descent = (float)px * 0.22f;
    }
    ascent /= scale;
    descent /= scale;
    line_h = ceilf((font_size > 0.0f ? font_size : 14.0f) * 1.38f);
    if (line_h < ascent + descent) line_h = ascent + descent;
    *out_line_h = line_h;
    *out_ascent = ascent;
    *out_descent = descent;
}

int npl_ui_text_measure_uncached(const char *utf8, size_t len, float font_size,
                            int weight, float max_width, float scale,
                            int family, NplUiTextMetrics *out_metrics)
{
    float line_h, ascent, descent, cur_x = 0.0f, max_x = 0.0f;
    int lines = 1;
    size_t pos = 0;

    if (!out_metrics) return -1;
    if (!(scale > 0.0f)) scale = 1.0f;
    text_line_metrics(font_size, weight, scale, family, &line_h, &ascent, &descent);
    if (!utf8) len = 0;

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
            int px = (int)lroundf((font_size > 0.0f ? font_size : 14.0f) * scale);
            const AtlasGlyph *g;
            float adv;
            if (px < 6) px = 6;
            if (px > 512) px = 512;
            g = get_or_rasterize_glyph(cp, px, weight, family);
            adv = g ? g->advance / scale : (font_size > 0.0f ? font_size : 14.0f) * 0.6f;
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
    out_metrics->ascent = ascent;
    out_metrics->descent = descent;
    return 0;
}

/* Output per glyph: 32 bytes (8 floats: x, y, w, h, u0, v0, u1, v1).
 * wrap_mode: 0 = wrap at max_width, 1 = stop at max_width, 2 = ellipsis. */
int npl_ui_text_shape_utf8(const char *utf8, size_t len, float font_size,
                           int weight, float max_width, float scale,
                           int wrap_mode, int family, uint8_t *out_glyphs,
                           size_t out_cap, uint32_t *out_count)


{
    float line_h, ascent, descent, half_leading;
    float cur_x = 0.0f;
    float cur_y = 0.0f;
    size_t pos = 0;
    uint32_t count = 0;
    uint32_t max_glyphs = (uint32_t)(out_cap / 32);
    uint32_t prev_count = 0;
    float prev_x = 0.0f;
    int px;

    if (out_count) *out_count = 0;
    if (!out_glyphs) return -1;
    if (!(scale > 0.0f)) scale = 1.0f;
    if (!utf8) len = 0;
    text_line_metrics(font_size, weight, scale, family, &line_h, &ascent, &descent);
    half_leading = (line_h - (ascent + descent)) * 0.5f;
    if (half_leading < 0.0f) half_leading = 0.0f;
    px = (int)lroundf((font_size > 0.0f ? font_size : 14.0f) * scale);
    if (px < 6) px = 6;
    if (px > 512) px = 512;

    while (pos < len) {
        uint32_t cp = 0;
        pos = next_utf8_cp(utf8, len, pos, &cp);
        if (cp == '\n') {
            if (wrap_mode != 0) break;
            cur_x = 0.0f;
            cur_y += line_h;
            continue;
        }
        if (cp == '\r') continue;
        {
            const AtlasGlyph *g = get_or_rasterize_glyph(cp, px, weight, family);
            float adv;
            float baseline_y;
            if (!g) continue;
            adv = g->advance / scale;
            if (max_width > 0.0f && cur_x > 0.0f && cur_x + adv > max_width) {
                if (wrap_mode == 0) {
                    cur_x = 0.0f;
                    cur_y += line_h;
                } else {
                    if (wrap_mode == 2) {
                        const AtlasGlyph *dot = get_or_rasterize_glyph(0x2026, px, weight, family);
                        float dot_adv = dot ? dot->advance / scale : 0.0f;
                        /* Make room for the ellipsis by dropping the last
                         * glyph rather than losing the indicator entirely. */
                        if (dot && count > 0 &&
                            cur_x + dot_adv > max_width) {
                            count = prev_count;
                            cur_x = prev_x;
                        }
                        if (dot && cur_x + dot_adv <= max_width &&
                            count < max_glyphs && dot->bw > 0.0f) {
                            float r[8];
                            baseline_y = cur_y + half_leading + ascent;
                            r[0] = cur_x + dot->bearing_x / scale;
                            r[1] = baseline_y - dot->bearing_y / scale;
                            r[2] = dot->bw / scale;
                            r[3] = dot->bh / scale;
                            r[4] = dot->u0;
                            r[5] = dot->v0;
                            r[6] = dot->u1;
                            r[7] = dot->v1;
                            memcpy(out_glyphs + (size_t)count * 32, r, 32);
                            count++;
                        }
                    }
                    break;
                }
            }
            prev_count = count;
            prev_x = cur_x;
            baseline_y = cur_y + half_leading + ascent;
            if (g->bw > 0.0f && g->bh > 0.0f && count < max_glyphs) {
                float rec[8];
                rec[0] = cur_x + g->bearing_x / scale;
                rec[1] = baseline_y - g->bearing_y / scale;
                rec[2] = g->bw / scale;
                rec[3] = g->bh / scale;
                rec[4] = g->u0;
                rec[5] = g->v0;
                rec[6] = g->u1;
                rec[7] = g->v1;
                memcpy(out_glyphs + (size_t)count * 32, rec, 32);
                count++;
            }
            cur_x += adv;
        }
    }

    if (out_count) *out_count = count;
    return (int)count;
}
static int text_has_glyph(uint32_t cp, int family)
{
#ifdef _WIN32
    if (g_atlas.hdc) {
        const wchar_t *face = (cp >= 0x2E80) ? L"Microsoft YaHei UI"
                                              : (family == 1 ? L"Consolas" : L"Segoe UI");
        HFONT hfont;
        HGDIOBJ old;
        WORD gi = 0xFFFF;
        wchar_t wch;
        if (cp > 0xFFFF) return 1; /* surrogate pairs are out of GDI's scope */
        hfont = CreateFontW(-14, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
                            DEFAULT_CHARSET, OUT_TT_PRECIS, CLIP_DEFAULT_PRECIS,
                            ANTIALIASED_QUALITY, DEFAULT_PITCH | FF_DONTCARE, face);
        old = SelectObject(g_atlas.hdc, hfont);
        wch = (wchar_t)cp;
        GetGlyphIndicesW(g_atlas.hdc, &wch, 1, &gi, GGI_MARK_NONEXISTING_GLYPHS);
        SelectObject(g_atlas.hdc, old);
        DeleteObject(hfont);
        return gi != 0xFFFF;
    }
    return 1;
#elif defined(__APPLE__)
    CGGlyph glyph = 0;
    CTFontRef font = mac_glyph_font(cp, 14, 400, family, &glyph);
    if (!font) return 0;
    CFRelease(font);
    return glyph != 0;
#elif defined(__linux__) && defined(NPL_UI_HAS_FREETYPE)
    {
        FT_Face faces[2];
        uint32_t count = 0;
        uint32_t i;
        if (family == 1 && g_atlas.ft_mono_face) {
            faces[count++] = g_atlas.ft_mono_face;
        } else {
            faces[count++] = g_atlas.ft_face;
        }
        if (g_atlas.ft_cjk_face && g_atlas.ft_cjk_face != faces[0]) {
            faces[count++] = g_atlas.ft_cjk_face;
        }
        for (i = 0; i < count; i++) {
            if (faces[i] && FT_Get_Char_Index(faces[i], cp) != 0) return 1;
        }
        return 0;
    }
#else
    (void)cp;
    (void)family;
    return 1;
#endif
}

int npl_ui_text_missing_glyphs(const char *utf8, size_t len, int family)
{
    size_t pos = 0;
    int missing = 0;
    if (!utf8) return 0;
    if (atlas_ensure_init() != 0) return -1;
    while (pos < len) {
        uint32_t cp = 0;
        pos = next_utf8_cp(utf8, len, pos, &cp);
        if (cp == 0) break;
        if (cp <= 0x20 || cp == 0x7F) continue;
        if (!text_has_glyph(cp, family)) missing++;
    }
    return missing;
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
