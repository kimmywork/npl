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
    float x, y;
    float coverage;
    uint32_t rgba;
    float clip_x, clip_y, clip_w, clip_h;
} WgpuPathVertex;

typedef struct {
    float rect[4];
    float radii[4];
    float tint[4];
    float rim[4];
    float params[4];
    float clip[4];
    uint32_t corner;            /* 0 = circular, 1 = continuous */
    uint32_t pad[3];
} WgpuGlassInstance;

typedef struct {
    float rect[4];
    float params[16];
    float clip[4];
} NplUiMaterialInstance;

typedef struct {
    uint32_t id;
    uint32_t gen;
    WGPURenderPipeline pipeline;
} NplUiMaterialPipe;

typedef struct {
    int kind; /* 0 = quad, 1 = glyph, 2 = path, 3 = image, 4 = material */
    uint32_t first;
    uint32_t count;
    uint32_t id;                    /* image texture id for kind == 3 */
} WgpuBatch;

typedef struct {
    WGPUTexture tex;
    WGPUTextureView view;
    uint32_t w, h;
} NplUiImageGpu;

#define NPL_UI_MAX_IMAGE_RESOURCES 256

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
    WGPUBindGroupLayout path_bgl;
    WGPURenderPipeline path_pipeline;
    WGPURenderPipeline image_pipeline;
    WGPUBindGroupLayout blit_bgl;
    WGPURenderPipeline blit_pipeline;
    WGPUBindGroupLayout kawase_bgl;
    WGPURenderPipeline kawase_pipeline;
    WGPUBindGroupLayout glass_bgl;
    WGPURenderPipeline glass_pipeline;
    WGPUBindGroupLayout material_bgl;
    WGPUPipelineLayout material_pl;
    WGPURenderPipeline default_material_pipeline;
    WGPUTexture material_dummy_tex;
    WGPUTextureView material_dummy_view;
    WGPUSampler material_sampler;
    NplUiMaterialPipe material_pipes[64];

    /* Reusable GPU buffers */
    WGPUBuffer uniform_buf;
    WGPUBuffer quad_buf;
    size_t quad_buf_cap;
    WGPUBuffer glyph_buf;
    size_t glyph_buf_cap;
    WGPUBuffer path_buf;
    size_t path_buf_cap;
    WGPUBuffer glass_buf;
    size_t glass_buf_cap;
    WGPUBuffer material_buf;
    size_t material_buf_cap;
    WGPUBuffer blur_param_buf;
    size_t blur_param_cap;

    /* Glyph atlas texture & sampler */
    WGPUTexture atlas_tex;
    WGPUTextureView atlas_view;
    WGPUSampler atlas_sampler;
    uint32_t atlas_w;
    uint32_t atlas_h;

    /* Persistent per-context GPU resources for CMD_IMAGE (ids are registry
     * keys; id 0 is unused). */
    NplUiImageGpu images[NPL_UI_MAX_IMAGE_RESOURCES];

    /* CPU scratch arrays reused across frames (zero per-frame malloc) */
    NplUiQuadInstance *quads;
    size_t quads_len;
    size_t quads_cap;

    WgpuGlyphInstance *glyphs;
    size_t glyphs_len;
    size_t glyphs_cap;

    WgpuPathVertex *paths;
    size_t paths_len;
    size_t paths_cap;

    WgpuGlassInstance *glasses;
    size_t glasses_len;
    size_t glasses_cap;

    NplUiMaterialInstance *material_cmds;
    int32_t *material_ids;
    size_t material_cmds_len;
    size_t material_cmds_cap;

    /* Offscreen scene + Kawase blur pyramid, created when glass is used. */
    WGPUTexture scene_tex;
    WGPUTextureView scene_view;
    uint32_t scene_w;
    uint32_t scene_h;
    WGPUTexture blur_tex[3];
    WGPUTextureView blur_view[3];
    uint32_t blur_w[3];
    uint32_t blur_h[3];
    WGPUSampler blur_sampler;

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
WGPUShaderModule npl_ui_gpu_create_module(WGPUDevice device, const char *code,
                                          const char *label);
int npl_ui_gpu_ensure_atlas(NplUiGpuContext *ctx, uint32_t w, uint32_t h);
int npl_ui_gpu_parse_draw_cmds(NplUiGpuContext *ctx, const uint8_t *bytes,
                               size_t len, float clear_rgba[4]);
int npl_ui_gpu_glass_ensure(NplUiGpuContext *ctx, uint32_t w, uint32_t h);
int npl_ui_gpu_material_init(NplUiGpuContext *ctx);
WGPURenderPipeline npl_ui_gpu_material_pipeline(NplUiGpuContext *ctx,
                                                uint32_t id);
int npl_ui_gpu_glass_composite(NplUiGpuContext *ctx, WGPUCommandEncoder enc,
                               WGPUTextureView target_view,
                               const float clear_rgba[4]);
int npl_ui_gpu_ensure_buffer(WGPUDevice device, WGPUBuffer *buf,
                             size_t *cap, size_t needed, WGPUBufferUsage usage,
                             const char *label);

#endif /* NPL_UI_GPU_INTERNAL_H */
