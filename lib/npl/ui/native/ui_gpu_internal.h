#ifndef NPL_UI_GPU_INTERNAL_H
#define NPL_UI_GPU_INTERNAL_H

#include "ui_internal.h"

#include <webgpu/webgpu.h>
#include <webgpu/wgpu.h>

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#define UI_WGPU_MAX_CLIP_DEPTH 32
#define UI_WGPU_INIT_QUADS 1024
#define UI_WGPU_INIT_GLYPHS 1024
#define UI_WGPU_INIT_BATCHES 64

typedef struct {
    float viewport_w;
    float viewport_h;
    float scale;
    float pad;
} WgpuUniforms;

typedef struct {
    float x, y, w, h;
    float u0, v0, u1, v1;
    uint32_t color_rgba;
    uint32_t is_color;
    float clip_x, clip_y, clip_w, clip_h;
    float pad0, pad1;
} WgpuGlyphInstance;

typedef struct {
    float x, y, w, h;
    uint32_t color_rgba;
    int32_t icon_id;
    float stroke;
    float pad;
    float clip_x, clip_y, clip_w, clip_h;
} WgpuIconInstance;

typedef struct {
    float x, y;
    float coverage;
    uint32_t rgba;
    float clip_x, clip_y, clip_w, clip_h;
} WgpuPathVertex;

typedef struct {
    int kind; /* 0 = quad, 1 = glyph, 2 = icon, 3 = path */
    uint32_t first;
    uint32_t count;
} WgpuBatch;

struct NplUiGpuContext {
    WGPUInstance instance;
    WGPUSurface surface;
    WGPUAdapter adapter;
    WGPUDevice device;
    WGPUQueue queue;
    WGPUTextureFormat format;
    uint32_t width;
    uint32_t height;
    int is_headless;

    /* Headless offscreen render target */
    WGPUTexture offscreen_tex;
    WGPUTextureView offscreen_view;

    /* Pipelines & bind group layouts */
    WGPUBindGroupLayout quad_bgl;
    WGPURenderPipeline quad_pipeline;
    WGPUBindGroupLayout glyph_bgl;
    WGPURenderPipeline glyph_pipeline;
    WGPUBindGroupLayout icon_bgl;
    WGPURenderPipeline icon_pipeline;
    WGPUBindGroupLayout path_bgl;
    WGPURenderPipeline path_pipeline;

    /* Reusable GPU buffers */
    WGPUBuffer uniform_buf;
    WGPUBuffer quad_buf;
    size_t quad_buf_cap;
    WGPUBuffer glyph_buf;
    size_t glyph_buf_cap;
    WGPUBuffer icon_buf;
    size_t icon_buf_cap;
    WGPUBuffer path_buf;
    size_t path_buf_cap;

    /* Glyph atlas texture & sampler */
    WGPUTexture atlas_tex;
    WGPUTextureView atlas_view;
    WGPUSampler atlas_sampler;
    uint32_t atlas_w;
    uint32_t atlas_h;

    /* CPU scratch arrays reused across frames (zero per-frame malloc) */
    NplUiQuadInstance *quads;
    size_t quads_len;
    size_t quads_cap;

    WgpuGlyphInstance *glyphs;
    size_t glyphs_len;
    size_t glyphs_cap;

    WgpuIconInstance *icons;
    size_t icons_len;
    size_t icons_cap;

    WgpuPathVertex *paths;
    size_t paths_len;
    size_t paths_cap;

    WgpuBatch *batches;
    size_t batches_len;
    size_t batches_cap;
};

static inline WGPUStringView wgpu_str(const char *s)
{
    WGPUStringView v;
    v.data = s;
    v.length = s ? WGPU_STRLEN : 0;
    return v;
}

int npl_ui_gpu_create_pipelines(NplUiGpuContext *ctx);
int npl_ui_gpu_ensure_atlas(NplUiGpuContext *ctx, uint32_t w, uint32_t h);
int npl_ui_gpu_parse_draw_cmds(NplUiGpuContext *ctx, const uint8_t *bytes,
                               size_t len, float clear_rgba[4]);
int npl_ui_gpu_ensure_buffer(WGPUDevice device, WGPUBuffer *buf,
                             size_t *cap, size_t needed, WGPUBufferUsage usage,
                             const char *label);

#endif /* NPL_UI_GPU_INTERNAL_H */
