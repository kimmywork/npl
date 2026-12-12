/*
 * ui_gpu_cmds.c — DrawCmd stream parsing, geometry staging and GPU buffer
 * growth for the wgpu-native backend.
 */

#include "ui_gpu_internal.h"

#include <stdlib.h>
#include <string.h>

static void unpack_rgba(float out[4], uint32_t c)
{
    out[0] = (float)((c >> 24) & 255u) / 255.0f;
    out[1] = (float)((c >> 16) & 255u) / 255.0f;
    out[2] = (float)((c >> 8) & 255u) / 255.0f;
    out[3] = (float)(c & 255u) / 255.0f;
}

static int push_batch(NplUiGpuContext *ctx, int kind, uint32_t idx)
{
    if (ctx->batches_len > 0 &&
        ctx->batches[ctx->batches_len - 1].kind == kind &&
        ctx->batches[ctx->batches_len - 1].first +
            ctx->batches[ctx->batches_len - 1].count == idx) {
        ctx->batches[ctx->batches_len - 1].count++;
        return 0;
    }
    if (ctx->batches_len >= ctx->batches_cap) {
        size_t ncap = ctx->batches_cap ? ctx->batches_cap * 2 : UI_WGPU_INIT_BATCHES;
        WgpuBatch *nb = (WgpuBatch *)realloc(ctx->batches, ncap * sizeof(*nb));
        if (!nb) return -1;
        ctx->batches = nb;
        ctx->batches_cap = ncap;
    }
    ctx->batches[ctx->batches_len].kind = kind;
    ctx->batches[ctx->batches_len].first = idx;
    ctx->batches[ctx->batches_len].count = 1;
    ctx->batches_len++;
    return 0;
}

static int push_image_batch(NplUiGpuContext *ctx, uint32_t idx, uint32_t id)
{
    WgpuBatch *b;
    if (ctx->batches_len >= ctx->batches_cap) {
        size_t ncap = ctx->batches_cap ? ctx->batches_cap * 2 : UI_WGPU_INIT_BATCHES;
        WgpuBatch *nb = (WgpuBatch *)realloc(ctx->batches, ncap * sizeof(*nb));
        if (!nb) return -1;
        ctx->batches = nb;
        ctx->batches_cap = ncap;
    }
    b = &ctx->batches[ctx->batches_len];
    memset(b, 0, sizeof(*b));
    b->kind = 3;
    b->first = idx;
    b->count = 1;
    b->id = id;
    ctx->batches_len++;
    return 0;
}

int npl_ui_gpu_parse_draw_cmds(NplUiGpuContext *ctx, const uint8_t *bytes,
                               size_t len, float clear_rgba[4])
{
    size_t pos = 0;
    float clip_stack[UI_WGPU_MAX_CLIP_DEPTH][4];
    int clip_depth = 0;

    ctx->quads_len = 0;
    ctx->glyphs_len = 0;
    ctx->paths_len = 0;
    ctx->glasses_len = 0;
    ctx->material_cmds_len = 0;
    ctx->batches_len = 0;
    clear_rgba[0] = 0.08f;
    clear_rgba[1] = 0.08f;
    clear_rgba[2] = 0.12f;
    clear_rgba[3] = 1.0f;

    while (pos + 4 <= len) {
        uint32_t op;
        memcpy(&op, bytes + pos, 4);
        pos += 4;

        if (op == NPL_UI_CMD_CLEAR) {
            if (pos + 16 > len) break;
            memcpy(clear_rgba, bytes + pos, 16);
            pos += 16;
        } else if (op == NPL_UI_CMD_PUSH_CLIP) {
            float rect[4];
            if (pos + 16 > len) break;
            memcpy(rect, bytes + pos, 16);
            pos += 16;
            if (clip_depth < UI_WGPU_MAX_CLIP_DEPTH) {
                if (clip_depth > 0) {
                    /* Intersect with parent clip rect */
                    float px0 = clip_stack[clip_depth - 1][0];
                    float py0 = clip_stack[clip_depth - 1][1];
                    float px1 = px0 + clip_stack[clip_depth - 1][2];
                    float py1 = py0 + clip_stack[clip_depth - 1][3];
                    float x0 = rect[0] > px0 ? rect[0] : px0;
                    float y0 = rect[1] > py0 ? rect[1] : py0;
                    float x1 = (rect[0] + rect[2]) < px1 ? (rect[0] + rect[2]) : px1;
                    float y1 = (rect[1] + rect[3]) < py1 ? (rect[1] + rect[3]) : py1;
                    clip_stack[clip_depth][0] = x0;
                    clip_stack[clip_depth][1] = y0;
                    clip_stack[clip_depth][2] = x1 > x0 ? (x1 - x0) : 0.0f;
                    clip_stack[clip_depth][3] = y1 > y0 ? (y1 - y0) : 0.0f;
                } else {
                    memcpy(clip_stack[clip_depth], rect, 16);
                }
                clip_depth++;
            }
        } else if (op == NPL_UI_CMD_POP_CLIP) {
            if (clip_depth > 0) clip_depth--;
        } else if (op == NPL_UI_CMD_QUAD) {
            NplUiQuadWire wq;
            NplUiQuadInstance inst;
            if (pos + sizeof(wq) > len) break;
            memcpy(&wq, bytes + pos, sizeof(wq));
            pos += sizeof(wq);
            if (ctx->quads_len >= ctx->quads_cap) {
                size_t ncap = ctx->quads_cap ? ctx->quads_cap * 2 : UI_WGPU_INIT_QUADS;
                NplUiQuadInstance *nq = (NplUiQuadInstance *)realloc(
                    ctx->quads, ncap * sizeof(*nq));
                if (!nq) return -1;
                ctx->quads = nq;
                ctx->quads_cap = ncap;
            }
            memcpy(&inst, &wq, sizeof(wq));
            inst.corner = wq.corner;
            inst.pad0 = inst.pad1 = inst.pad2 = 0;
            if (clip_depth > 0) {
                inst.clip_x = clip_stack[clip_depth - 1][0];
                inst.clip_y = clip_stack[clip_depth - 1][1];
                inst.clip_w = clip_stack[clip_depth - 1][2];
                inst.clip_h = clip_stack[clip_depth - 1][3];
            } else {
                inst.clip_x = 0.0f;
                inst.clip_y = 0.0f;
                inst.clip_w = -1.0f;
                inst.clip_h = -1.0f;
            }
            if (push_batch(ctx, 0, (uint32_t)ctx->quads_len) != 0) return -1;
            ctx->quads[ctx->quads_len++] = inst;
        } else if (op == NPL_UI_CMD_GLYPH) {
            NplUiGlyphWire wg;
            WgpuGlyphInstance gi;
            if (pos + sizeof(wg) > len) break;
            memcpy(&wg, bytes + pos, sizeof(wg));
            pos += sizeof(wg);
            if (ctx->glyphs_len >= ctx->glyphs_cap) {
                size_t ncap = ctx->glyphs_cap ? ctx->glyphs_cap * 2 : UI_WGPU_INIT_GLYPHS;
                WgpuGlyphInstance *ng = (WgpuGlyphInstance *)realloc(
                    ctx->glyphs, ncap * sizeof(*ng));
                if (!ng) return -1;
                ctx->glyphs = ng;
                ctx->glyphs_cap = ncap;
            }
            memset(&gi, 0, sizeof(gi));
            gi.x = wg.x; gi.y = wg.y; gi.w = wg.w; gi.h = wg.h;
            gi.u0 = wg.u0; gi.v0 = wg.v0; gi.u1 = wg.u1; gi.v1 = wg.v1;
            gi.color_rgba = wg.color_rgba;
            gi.is_color = wg.is_color;
            if (clip_depth > 0) {
                gi.clip_x = clip_stack[clip_depth - 1][0];
                gi.clip_y = clip_stack[clip_depth - 1][1];
                gi.clip_w = clip_stack[clip_depth - 1][2];
                gi.clip_h = clip_stack[clip_depth - 1][3];
            } else {
                gi.clip_w = -1.0f;
                gi.clip_h = -1.0f;
            }
            if (push_batch(ctx, 1, (uint32_t)ctx->glyphs_len) != 0) return -1;
            ctx->glyphs[ctx->glyphs_len++] = gi;
        } else if (op == NPL_UI_CMD_IMAGE) {
            NplUiImageWire wi;
            WgpuGlyphInstance ii;
            if (pos + sizeof(wi) > len) break;
            memcpy(&wi, bytes + pos, sizeof(wi));
            pos += sizeof(wi);
            if (ctx->glyphs_len >= ctx->glyphs_cap) {
                size_t ncap = ctx->glyphs_cap ? ctx->glyphs_cap * 2 : UI_WGPU_INIT_GLYPHS;
                WgpuGlyphInstance *ng = (WgpuGlyphInstance *)realloc(
                    ctx->glyphs, ncap * sizeof(*ng));
                if (!ng) return -1;
                ctx->glyphs = ng;
                ctx->glyphs_cap = ncap;
            }
            memset(&ii, 0, sizeof(ii));
            ii.x = wi.x; ii.y = wi.y; ii.w = wi.w; ii.h = wi.h;
            ii.u0 = wi.u0; ii.v0 = wi.v0; ii.u1 = wi.u1; ii.v1 = wi.v1;
            ii.color_rgba = wi.tint_rgba;
            ii.is_color = 1;
            if (clip_depth > 0) {
                memcpy(&ii.clip_x, &clip_stack[clip_depth - 1][0], 4u * sizeof(float));
            } else {
                ii.clip_w = -1.0f;
                ii.clip_h = -1.0f;
            }
            if (push_image_batch(ctx, (uint32_t)ctx->glyphs_len,
                                 wi.texture_id) != 0) return -1;
            ctx->glyphs[ctx->glyphs_len++] = ii;
        } else if (op == NPL_UI_CMD_GLASS) {
            NplUiGlassWire wg;
            WgpuGlassInstance gi;
            if (pos + sizeof(wg) > len) break;
            memcpy(&wg, bytes + pos, sizeof(wg));
            pos += sizeof(wg);
            if (ctx->glasses_len >= ctx->glasses_cap) {
                size_t ncap = ctx->glasses_cap ? ctx->glasses_cap * 2 : 64;
                WgpuGlassInstance *ng = (WgpuGlassInstance *)realloc(
                    ctx->glasses, ncap * sizeof(*ng));
                if (!ng) return -1;
                ctx->glasses = ng;
                ctx->glasses_cap = ncap;
            }
            memset(&gi, 0, sizeof(gi));
            gi.rect[0] = wg.x; gi.rect[1] = wg.y;
            gi.rect[2] = wg.w; gi.rect[3] = wg.h;
            gi.radii[0] = wg.r0; gi.radii[1] = wg.r1;
            gi.radii[2] = wg.r2; gi.radii[3] = wg.r3;
            unpack_rgba(gi.tint, wg.tint_rgba);
            unpack_rgba(gi.rim, wg.rim_rgba);
            gi.params[0] = wg.edge_width;
            gi.params[1] = wg.strength;
            gi.params[2] = wg.dispersion;
            gi.params[3] = 1.0f;
            gi.corner = wg.corner;
            if (clip_depth > 0) {
                memcpy(gi.clip, clip_stack[clip_depth - 1], 16);
            } else {
                gi.clip[2] = -1.0f;
                gi.clip[3] = -1.0f;
            }
            ctx->glasses[ctx->glasses_len++] = gi;
        } else if (op == NPL_UI_CMD_MATERIAL) {
            NplUiMaterialWire wm;
            NplUiMaterialInstance mi;
            if (pos + sizeof(wm) > len) break;
            memcpy(&wm, bytes + pos, sizeof(wm));
            pos += sizeof(wm);
            if (ctx->material_cmds_len >= ctx->material_cmds_cap) {
                size_t ncap = ctx->material_cmds_cap ? ctx->material_cmds_cap * 2 : 64;
                NplUiMaterialInstance *nm = (NplUiMaterialInstance *)realloc(
                    ctx->material_cmds, ncap * sizeof(*nm));
                int32_t *ni = (int32_t *)realloc(
                    ctx->material_ids, ncap * sizeof(*ni));
                if (!nm || !ni) {
                    if (nm) ctx->material_cmds = nm;
                    if (ni) ctx->material_ids = ni;
                    return -1;
                }
                ctx->material_cmds = nm;
                ctx->material_ids = ni;
                ctx->material_cmds_cap = ncap;
            }
            memset(&mi, 0, sizeof(mi));
            mi.rect[0] = wm.x;
            mi.rect[1] = wm.y;
            mi.rect[2] = wm.w;
            mi.rect[3] = wm.h;
            memcpy(mi.params, wm.params, sizeof(mi.params));
            if (clip_depth > 0) {
                memcpy(mi.clip, clip_stack[clip_depth - 1], 16);
            } else {
                mi.clip[2] = -1.0f;
                mi.clip[3] = -1.0f;
            }
            ctx->material_ids[ctx->material_cmds_len] = wm.material_id;
            ctx->material_cmds[ctx->material_cmds_len++] = mi;
        } else if (op == NPL_UI_CMD_PATH) {
            uint32_t count, k;
            uint32_t first;
            if (pos + 4 > len) break;
            memcpy(&count, bytes + pos, 4);
            pos += 4;
            if (pos + (size_t)count * sizeof(NplUiPathVertex) > len) break;
            if (count == 0) continue;
            if (ctx->paths_len + count > ctx->paths_cap) {
                size_t ncap = ctx->paths_cap ? ctx->paths_cap * 2 : 4096;
                WgpuPathVertex *np;
                while (ncap < ctx->paths_len + count) ncap *= 2;
                np = (WgpuPathVertex *)realloc(ctx->paths, ncap * sizeof(*np));
                if (!np) return -1;
                ctx->paths = np;
                ctx->paths_cap = ncap;
            }
            first = (uint32_t)ctx->paths_len;
            for (k = 0; k < count; k++) {
                NplUiPathVertex pv;
                WgpuPathVertex *dst = &ctx->paths[ctx->paths_len++];
                memcpy(&pv, bytes + pos, sizeof(pv));
                pos += sizeof(pv);
                dst->x = pv.x;
                dst->y = pv.y;
                dst->coverage = pv.coverage;
                dst->rgba = pv.rgba;
                if (clip_depth > 0) {
                    dst->clip_x = clip_stack[clip_depth - 1][0];
                    dst->clip_y = clip_stack[clip_depth - 1][1];
                    dst->clip_w = clip_stack[clip_depth - 1][2];
                    dst->clip_h = clip_stack[clip_depth - 1][3];
                } else {
                    dst->clip_x = 0.0f;
                    dst->clip_y = 0.0f;
                    dst->clip_w = -1.0f;
                    dst->clip_h = -1.0f;
                }
            }
            if (ctx->batches_len > 0 &&
                ctx->batches[ctx->batches_len - 1].kind == 2 &&
                ctx->batches[ctx->batches_len - 1].first +
                        ctx->batches[ctx->batches_len - 1].count == first) {
                ctx->batches[ctx->batches_len - 1].count += count;
            } else {
                if (push_batch(ctx, 2, first) != 0) return -1;
                ctx->batches[ctx->batches_len - 1].count = count;
            }
        } else {
            break;
        }
    }
    return 0;
}

int npl_ui_gpu_ensure_buffer(WGPUDevice device, WGPUBuffer *buf,
                             size_t *cap, size_t needed, WGPUBufferUsage usage,
                             const char *label)
{
    WGPUBufferDescriptor bd;
    size_t alloc_size;
    if (needed == 0) needed = 256;
    if (*buf && *cap >= needed) return 0;
    if (*buf) wgpuBufferRelease(*buf);

    alloc_size = needed < 4096 ? 4096 : needed * 2;
    memset(&bd, 0, sizeof(bd));
    bd.label = wgpu_str(label);
    bd.size = alloc_size;
    bd.usage = usage | WGPUBufferUsage_CopyDst;
    *buf = wgpuDeviceCreateBuffer(device, &bd);
    if (!*buf) {
        *cap = 0;
        return -1;
    }
    *cap = alloc_size;
    return 0;
}
