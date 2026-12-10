/*
 * ui_gpu_wgpu.c — wgpu-native v29.0.1.1 implementation of NplUiGpuBackend.
 *
 * Renders flat DrawCmd bytevectors using two compact instanced WGSL pipelines:
 *   1. Analytical SDF Rounded-Rect Quad Uber-Shader (fill, vertical gradient,
 *      4-corner radii, border, soft drop shadow, per-instance clip rect).
 *   2. Glyph Atlas Textured Quad Shader (R8 alpha tint + RGBA8 color emoji).
 *
 * Supports both windowed surfaces (DX12 / Vulkan / Metal) and headless
 * offscreen RGBA8 render targets with pixel readback for CI testing.
 */

#include "ui_internal.h"
#include "ui_shaders_embedded.h"

#include <webgpu/webgpu.h>
#include <webgpu/wgpu.h>

#include <math.h>
#include <stdio.h>
#include <sys/stat.h>
#include <stdlib.h>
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
    int kind; /* 0 = quad, 1 = glyph, 2 = icon */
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

    /* Reusable GPU buffers */
    WGPUBuffer uniform_buf;
    WGPUBuffer quad_buf;
    size_t quad_buf_cap;
    WGPUBuffer glyph_buf;
    size_t glyph_buf_cap;
    WGPUBuffer icon_buf;
    size_t icon_buf_cap;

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

    WgpuBatch *batches;
    size_t batches_len;
    size_t batches_cap;
};

static WGPUStringView wgpu_str(const char *s)
{
    WGPUStringView v;
    v.data = s;
    v.length = s ? WGPU_STRLEN : 0;
    return v;
}

typedef struct {
    WGPUAdapter adapter;
    int done;
} AdapterReqState;

static void on_adapter_ready(WGPURequestAdapterStatus status,
                             WGPUAdapter adapter, WGPUStringView message,
                             void *userdata1, void *userdata2)
{
    AdapterReqState *st = (AdapterReqState *)userdata1;
    (void)message;
    (void)userdata2;
    if (status == WGPURequestAdapterStatus_Success) {
        st->adapter = adapter;
    }
    st->done = 1;
}

typedef struct {
    WGPUDevice device;
    int done;
} DeviceReqState;

static void on_device_ready(WGPURequestDeviceStatus status,
                            WGPUDevice device, WGPUStringView message,
                            void *userdata1, void *userdata2)
{
    DeviceReqState *st = (DeviceReqState *)userdata1;
    (void)message;
    (void)userdata2;
    if (status == WGPURequestDeviceStatus_Success) {
        st->device = device;
    }
    st->done = 1;
}

typedef struct {
    WGPUMapAsyncStatus status;
    int done;
} MapReqState;

static void on_buffer_mapped(WGPUMapAsyncStatus status, WGPUStringView message,
                             void *userdata1, void *userdata2)
{
    MapReqState *st = (MapReqState *)userdata1;
    (void)message;
    (void)userdata2;
    st->status = status;
    st->done = 1;
}


static char *read_text_file(const char *path)
{
    FILE *f;
    long n;
    char *buf;
#ifndef _WIN32
    {
        struct stat st;
        if (stat(path, &st) == 0 && S_ISDIR(st.st_mode)) return NULL;
    }
#endif
    f = fopen(path, "rb");
    if (!f) return NULL;
    if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return NULL; }
    n = ftell(f);
    if (n < 0 || fseek(f, 0, SEEK_SET) != 0) { fclose(f); return NULL; }
    buf = (char *)malloc((size_t)n + 1);
    if (!buf) { fclose(f); return NULL; }
    if (n > 0 && fread(buf, 1, (size_t)n, f) != (size_t)n) {
        free(buf); fclose(f); return NULL;
    }
    buf[n] = '\0';
    fclose(f);
    return buf;
}

/* Development override: NPL_UI_SHADER_DIR points at shaders/*.wgsl.  The
 * embedded copy is used when the directory is absent or the file is missing. */
static char *load_shader_override(const char *name)
{
    const char *dir = getenv("NPL_UI_SHADER_DIR");
    char path[1024];
    char *common;
    char *body;
    char *out;
    size_t cl, bl;
    if (!dir || !dir[0]) return NULL;
    snprintf(path, sizeof(path), "%s/common.wgsl", dir);
    common = read_text_file(path);
    if (!common) return NULL;
    snprintf(path, sizeof(path), "%s/%s", dir, name);
    body = read_text_file(path);
    if (!body) { free(common); return NULL; }
    cl = strlen(common);
    bl = strlen(body);
    out = (char *)malloc(cl + bl + 2);
    if (out) {
        memcpy(out, common, cl);
        out[cl] = '\n';
        memcpy(out + cl + 1, body, bl);
        out[cl + 1 + bl] = '\0';
    }
    free(common);
    free(body);
    return out;
}

static WGPUShaderModule create_wgsl_module(WGPUDevice device, const char *code,
                                           const char *label)
{
    WGPUShaderSourceWGSL wgsl;
    WGPUShaderModuleDescriptor desc;
    memset(&wgsl, 0, sizeof(wgsl));
    wgsl.chain.sType = WGPUSType_ShaderSourceWGSL;
    wgsl.code = wgpu_str(code);

    memset(&desc, 0, sizeof(desc));
    desc.nextInChain = &wgsl.chain;
    desc.label = wgpu_str(label);
    return wgpuDeviceCreateShaderModule(device, &desc);
}

static int ensure_atlas_texture(NplUiGpuContext *ctx, uint32_t w, uint32_t h)
{
    WGPUTextureDescriptor td;
    if (ctx->atlas_tex && ctx->atlas_w == w && ctx->atlas_h == h) return 0;

    if (ctx->atlas_view) wgpuTextureViewRelease(ctx->atlas_view);
    if (ctx->atlas_tex) wgpuTextureRelease(ctx->atlas_tex);
    ctx->atlas_view = NULL;
    ctx->atlas_tex = NULL;

    memset(&td, 0, sizeof(td));
    td.label = wgpu_str("npl_ui_glyph_atlas");
    td.usage = WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst;
    td.dimension = WGPUTextureDimension_2D;
    td.size.width = w;
    td.size.height = h;
    td.size.depthOrArrayLayers = 1;
    td.format = WGPUTextureFormat_RGBA8Unorm;
    td.mipLevelCount = 1;
    td.sampleCount = 1;

    ctx->atlas_tex = wgpuDeviceCreateTexture(ctx->device, &td);
    if (!ctx->atlas_tex) return -1;
    ctx->atlas_view = wgpuTextureCreateView(ctx->atlas_tex, NULL);
    if (!ctx->atlas_view) return -1;
    ctx->atlas_w = w;
    ctx->atlas_h = h;
    return 0;
}

static int create_pipelines(NplUiGpuContext *ctx)
{
    WGPUBlendState blend;
    WGPUColorTargetState color_target;
    WGPUShaderModule quad_mod;
    WGPUShaderModule glyph_mod;
    WGPUBindGroupLayoutEntry quad_entries[2];
    WGPUBindGroupLayoutDescriptor bgl_desc;
    WGPUPipelineLayoutDescriptor pl_desc;
    WGPUPipelineLayout pl;
    WGPUFragmentState frag;
    WGPURenderPipelineDescriptor rp_desc;
    WGPUBindGroupLayoutEntry glyph_entries[4];
    WGPUSamplerDescriptor samp_desc;
    WGPUBufferDescriptor buf_desc;
    uint8_t white_px[4] = {255, 255, 255, 255};

    memset(&blend, 0, sizeof(blend));
    blend.color.operation = WGPUBlendOperation_Add;
    blend.color.srcFactor = WGPUBlendFactor_One;
    blend.color.dstFactor = WGPUBlendFactor_OneMinusSrcAlpha;
    blend.alpha.operation = WGPUBlendOperation_Add;
    blend.alpha.srcFactor = WGPUBlendFactor_One;
    blend.alpha.dstFactor = WGPUBlendFactor_OneMinusSrcAlpha;

    memset(&color_target, 0, sizeof(color_target));
    color_target.format = ctx->format;
    color_target.blend = &blend;
    color_target.writeMask = WGPUColorWriteMask_All;

    /* Uniform buffer */
    memset(&buf_desc, 0, sizeof(buf_desc));
    buf_desc.label = wgpu_str("npl_ui_uniforms");
    buf_desc.size = sizeof(WgpuUniforms);
    buf_desc.usage = WGPUBufferUsage_Uniform | WGPUBufferUsage_CopyDst;
    ctx->uniform_buf = wgpuDeviceCreateBuffer(ctx->device, &buf_desc);
    if (!ctx->uniform_buf) return -1;

    /* Quad pipeline */
    memset(quad_entries, 0, sizeof(quad_entries));
    quad_entries[0].binding = 0;
    quad_entries[0].visibility = WGPUShaderStage_Vertex | WGPUShaderStage_Fragment;
    quad_entries[0].buffer.type = WGPUBufferBindingType_Uniform;
    quad_entries[1].binding = 1;
    quad_entries[1].visibility = WGPUShaderStage_Vertex | WGPUShaderStage_Fragment;
    quad_entries[1].buffer.type = WGPUBufferBindingType_ReadOnlyStorage;

    memset(&bgl_desc, 0, sizeof(bgl_desc));
    bgl_desc.entryCount = 2;
    bgl_desc.entries = quad_entries;
    ctx->quad_bgl = wgpuDeviceCreateBindGroupLayout(ctx->device, &bgl_desc);
    if (!ctx->quad_bgl) return -1;

    memset(&pl_desc, 0, sizeof(pl_desc));
    pl_desc.bindGroupLayoutCount = 1;
    pl_desc.bindGroupLayouts = &ctx->quad_bgl;
    pl = wgpuDeviceCreatePipelineLayout(ctx->device, &pl_desc);
    {
        char *src = load_shader_override("quad.wgsl");
        quad_mod = create_wgsl_module(ctx->device,
                                      src ? src : NPL_UI_QUAD_WGSL,
                                      "npl_ui_quad_wgsl");
        free(src);
    }

    memset(&frag, 0, sizeof(frag));
    frag.module = quad_mod;
    frag.entryPoint = wgpu_str("fs_main");
    frag.targetCount = 1;
    frag.targets = &color_target;

    memset(&rp_desc, 0, sizeof(rp_desc));
    rp_desc.label = wgpu_str("npl_ui_quad_pipeline");
    rp_desc.layout = pl;
    rp_desc.vertex.module = quad_mod;
    rp_desc.vertex.entryPoint = wgpu_str("vs_main");
    rp_desc.primitive.topology = WGPUPrimitiveTopology_TriangleList;
    rp_desc.primitive.frontFace = WGPUFrontFace_CCW;
    rp_desc.primitive.cullMode = WGPUCullMode_None;
    rp_desc.multisample.count = 1;
    rp_desc.multisample.mask = ~0u;
    rp_desc.fragment = &frag;

    ctx->quad_pipeline = wgpuDeviceCreateRenderPipeline(ctx->device, &rp_desc);
    wgpuShaderModuleRelease(quad_mod);
    wgpuPipelineLayoutRelease(pl);
    if (!ctx->quad_pipeline) return -1;

    /* Glyph pipeline */
    memset(glyph_entries, 0, sizeof(glyph_entries));
    glyph_entries[0].binding = 0;
    glyph_entries[0].visibility = WGPUShaderStage_Vertex | WGPUShaderStage_Fragment;
    glyph_entries[0].buffer.type = WGPUBufferBindingType_Uniform;
    glyph_entries[1].binding = 1;
    glyph_entries[1].visibility = WGPUShaderStage_Vertex | WGPUShaderStage_Fragment;
    glyph_entries[1].buffer.type = WGPUBufferBindingType_ReadOnlyStorage;
    glyph_entries[2].binding = 2;
    glyph_entries[2].visibility = WGPUShaderStage_Fragment;
    glyph_entries[2].texture.sampleType = WGPUTextureSampleType_Float;
    glyph_entries[2].texture.viewDimension = WGPUTextureViewDimension_2D;
    glyph_entries[3].binding = 3;
    glyph_entries[3].visibility = WGPUShaderStage_Fragment;
    glyph_entries[3].sampler.type = WGPUSamplerBindingType_Filtering;

    memset(&bgl_desc, 0, sizeof(bgl_desc));
    bgl_desc.entryCount = 4;
    bgl_desc.entries = glyph_entries;
    ctx->glyph_bgl = wgpuDeviceCreateBindGroupLayout(ctx->device, &bgl_desc);
    if (!ctx->glyph_bgl) return -1;

    memset(&pl_desc, 0, sizeof(pl_desc));
    pl_desc.bindGroupLayoutCount = 1;
    pl_desc.bindGroupLayouts = &ctx->glyph_bgl;
    pl = wgpuDeviceCreatePipelineLayout(ctx->device, &pl_desc);
    {
        char *src = load_shader_override("glyph.wgsl");
        glyph_mod = create_wgsl_module(ctx->device,
                                       src ? src : NPL_UI_GLYPH_WGSL,
                                       "npl_ui_glyph_wgsl");
        free(src);
    }

    frag.module = glyph_mod;
    rp_desc.label = wgpu_str("npl_ui_glyph_pipeline");
    rp_desc.layout = pl;
    rp_desc.vertex.module = glyph_mod;
    ctx->glyph_pipeline = wgpuDeviceCreateRenderPipeline(ctx->device, &rp_desc);
    wgpuShaderModuleRelease(glyph_mod);
    wgpuPipelineLayoutRelease(pl);
    if (!ctx->glyph_pipeline) return -1;

    /* Icon SDF pipeline */
    {
        WGPUBindGroupLayoutEntry icon_entries[2];
        WGPUShaderModule icon_mod;
        memset(icon_entries, 0, sizeof(icon_entries));
        icon_entries[0].binding = 0;
        icon_entries[0].visibility = WGPUShaderStage_Vertex | WGPUShaderStage_Fragment;
        icon_entries[0].buffer.type = WGPUBufferBindingType_Uniform;
        icon_entries[1].binding = 1;
        icon_entries[1].visibility = WGPUShaderStage_Vertex | WGPUShaderStage_Fragment;
        icon_entries[1].buffer.type = WGPUBufferBindingType_ReadOnlyStorage;
        memset(&bgl_desc, 0, sizeof(bgl_desc));
        bgl_desc.entryCount = 2;
        bgl_desc.entries = icon_entries;
        ctx->icon_bgl = wgpuDeviceCreateBindGroupLayout(ctx->device, &bgl_desc);
        if (!ctx->icon_bgl) return -1;
        memset(&pl_desc, 0, sizeof(pl_desc));
        pl_desc.bindGroupLayoutCount = 1;
        pl_desc.bindGroupLayouts = &ctx->icon_bgl;
        pl = wgpuDeviceCreatePipelineLayout(ctx->device, &pl_desc);
        {
            char *src = load_shader_override("icon_sdf.wgsl");
            icon_mod = create_wgsl_module(ctx->device,
                                          src ? src : NPL_UI_ICON_SDF_WGSL,
                                          "npl_ui_icon_wgsl");
            free(src);
        }
        memset(&frag, 0, sizeof(frag));
        frag.module = icon_mod;
        frag.entryPoint = wgpu_str("fs_main");
        frag.targetCount = 1;
        frag.targets = &color_target;
        memset(&rp_desc, 0, sizeof(rp_desc));
        rp_desc.label = wgpu_str("npl_ui_icon_pipeline");
        rp_desc.layout = pl;
        rp_desc.vertex.module = icon_mod;
        rp_desc.vertex.entryPoint = wgpu_str("vs_main");
        rp_desc.primitive.topology = WGPUPrimitiveTopology_TriangleList;
        rp_desc.primitive.frontFace = WGPUFrontFace_CCW;
        rp_desc.primitive.cullMode = WGPUCullMode_None;
        rp_desc.multisample.count = 1;
        rp_desc.multisample.mask = ~0u;
        rp_desc.fragment = &frag;
        ctx->icon_pipeline = wgpuDeviceCreateRenderPipeline(ctx->device, &rp_desc);
        wgpuShaderModuleRelease(icon_mod);
        wgpuPipelineLayoutRelease(pl);
        if (!ctx->icon_pipeline) return -1;
    }

    memset(&samp_desc, 0, sizeof(samp_desc));
    samp_desc.addressModeU = WGPUAddressMode_ClampToEdge;
    samp_desc.addressModeV = WGPUAddressMode_ClampToEdge;
    samp_desc.addressModeW = WGPUAddressMode_ClampToEdge;
    samp_desc.magFilter = WGPUFilterMode_Linear;
    samp_desc.minFilter = WGPUFilterMode_Linear;
    samp_desc.mipmapFilter = WGPUMipmapFilterMode_Nearest;
    samp_desc.lodMaxClamp = 1.0f;
    samp_desc.maxAnisotropy = 1;
    ctx->atlas_sampler = wgpuDeviceCreateSampler(ctx->device, &samp_desc);

    if (ensure_atlas_texture(ctx, 1, 1) != 0) return -1;
    {
        WGPUTexelCopyTextureInfo dst;
        WGPUTexelCopyBufferLayout layout;
        WGPUExtent3D ext = {1, 1, 1};
        memset(&dst, 0, sizeof(dst));
        dst.texture = ctx->atlas_tex;
        memset(&layout, 0, sizeof(layout));
        layout.bytesPerRow = 4;
        layout.rowsPerImage = 1;
        wgpuQueueWriteTexture(ctx->queue, &dst, white_px, 4, &layout, &ext);
    }

    return 0;
}

static int create_offscreen_target(NplUiGpuContext *ctx, uint32_t w, uint32_t h)
{
    WGPUTextureDescriptor td;
    if (ctx->offscreen_view) wgpuTextureViewRelease(ctx->offscreen_view);
    if (ctx->offscreen_tex) wgpuTextureRelease(ctx->offscreen_tex);
    ctx->offscreen_view = NULL;
    ctx->offscreen_tex = NULL;

    memset(&td, 0, sizeof(td));
    td.label = wgpu_str("npl_ui_offscreen");
    td.usage = WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc;
    td.dimension = WGPUTextureDimension_2D;
    td.size.width = w > 0 ? w : 1;
    td.size.height = h > 0 ? h : 1;
    td.size.depthOrArrayLayers = 1;
    td.format = ctx->format;
    td.mipLevelCount = 1;
    td.sampleCount = 1;

    ctx->offscreen_tex = wgpuDeviceCreateTexture(ctx->device, &td);
    if (!ctx->offscreen_tex) return -1;
    ctx->offscreen_view = wgpuTextureCreateView(ctx->offscreen_tex, NULL);
    return ctx->offscreen_view ? 0 : -1;
}

static void configure_surface(NplUiGpuContext *ctx, uint32_t w, uint32_t h)
{
    WGPUSurfaceConfiguration cfg;
    if (!ctx->surface || w == 0 || h == 0) return;
    memset(&cfg, 0, sizeof(cfg));
    cfg.device = ctx->device;
    cfg.format = ctx->format;
    cfg.usage = WGPUTextureUsage_RenderAttachment;
    cfg.width = w;
    cfg.height = h;
    cfg.presentMode = WGPUPresentMode_Fifo;
    cfg.alphaMode = WGPUCompositeAlphaMode_Auto;
    wgpuSurfaceConfigure(ctx->surface, &cfg);
}

static void wgpu_destroy_ctx(NplUiGpuContext *ctx)
{
    if (!ctx) return;
    free(ctx->quads);
    free(ctx->glyphs);
    free(ctx->batches);
    free(ctx->icons);
    if (ctx->quad_buf) wgpuBufferRelease(ctx->quad_buf);
    if (ctx->glyph_buf) wgpuBufferRelease(ctx->glyph_buf);
    if (ctx->icon_buf) wgpuBufferRelease(ctx->icon_buf);
    if (ctx->uniform_buf) wgpuBufferRelease(ctx->uniform_buf);
    if (ctx->atlas_sampler) wgpuSamplerRelease(ctx->atlas_sampler);
    if (ctx->atlas_view) wgpuTextureViewRelease(ctx->atlas_view);
    if (ctx->atlas_tex) wgpuTextureRelease(ctx->atlas_tex);
    if (ctx->offscreen_view) wgpuTextureViewRelease(ctx->offscreen_view);
    if (ctx->offscreen_tex) wgpuTextureRelease(ctx->offscreen_tex);
    if (ctx->quad_pipeline) wgpuRenderPipelineRelease(ctx->quad_pipeline);
    if (ctx->glyph_pipeline) wgpuRenderPipelineRelease(ctx->glyph_pipeline);
    if (ctx->icon_pipeline) wgpuRenderPipelineRelease(ctx->icon_pipeline);
    if (ctx->quad_bgl) wgpuBindGroupLayoutRelease(ctx->quad_bgl);
    if (ctx->glyph_bgl) wgpuBindGroupLayoutRelease(ctx->glyph_bgl);
    if (ctx->queue) wgpuQueueRelease(ctx->queue);
    if (ctx->device) wgpuDeviceRelease(ctx->device);
    if (ctx->adapter) wgpuAdapterRelease(ctx->adapter);
    if (ctx->surface) wgpuSurfaceRelease(ctx->surface);
    if (ctx->instance) wgpuInstanceRelease(ctx->instance);
    free(ctx);
}

static NplUiGpuContext *wgpu_create_common(const NplUiNativeSurface *surface,
                                           uint32_t width, uint32_t height,
                                           int headless)
{
    NplUiGpuContext *ctx;
    WGPUInstanceDescriptor inst_desc;
    WGPURequestAdapterOptions adapter_opts;
    WGPURequestAdapterCallbackInfo adapter_cb;
    AdapterReqState adapter_st;
    WGPUDeviceDescriptor dev_desc;
    WGPURequestDeviceCallbackInfo dev_cb;
    DeviceReqState dev_st;

    ctx = (NplUiGpuContext *)calloc(1, sizeof(*ctx));
    if (!ctx) return NULL;
    ctx->width = width > 0 ? width : 1;
    ctx->height = height > 0 ? height : 1;
    ctx->is_headless = headless;

    memset(&inst_desc, 0, sizeof(inst_desc));
    ctx->instance = wgpuCreateInstance(&inst_desc);
    if (!ctx->instance) goto fail;

    if (!headless && surface && surface->kind != NPL_UI_SURFACE_NONE) {
        WGPUSurfaceDescriptor sdesc;
        memset(&sdesc, 0, sizeof(sdesc));
        if (surface->kind == NPL_UI_SURFACE_WIN32) {
            WGPUSurfaceSourceWindowsHWND src;
            memset(&src, 0, sizeof(src));
            src.chain.sType = WGPUSType_SurfaceSourceWindowsHWND;
            src.hwnd = surface->ptr1;
            src.hinstance = surface->ptr2;
            sdesc.nextInChain = &src.chain;
            ctx->surface = wgpuInstanceCreateSurface(ctx->instance, &sdesc);
        } else if (surface->kind == NPL_UI_SURFACE_XLIB) {
            WGPUSurfaceSourceXlibWindow src;
            memset(&src, 0, sizeof(src));
            src.chain.sType = WGPUSType_SurfaceSourceXlibWindow;
            src.display = surface->ptr1;
            src.window = surface->id;
            sdesc.nextInChain = &src.chain;
            ctx->surface = wgpuInstanceCreateSurface(ctx->instance, &sdesc);
        } else if (surface->kind == NPL_UI_SURFACE_WAYLAND) {
            WGPUSurfaceSourceWaylandSurface src;
            memset(&src, 0, sizeof(src));
            src.chain.sType = WGPUSType_SurfaceSourceWaylandSurface;
            src.display = surface->ptr1;
            src.surface = surface->ptr2;
            sdesc.nextInChain = &src.chain;
            ctx->surface = wgpuInstanceCreateSurface(ctx->instance, &sdesc);
        } else if (surface->kind == NPL_UI_SURFACE_METAL) {
            WGPUSurfaceSourceMetalLayer src;
            memset(&src, 0, sizeof(src));
            src.chain.sType = WGPUSType_SurfaceSourceMetalLayer;
            src.layer = surface->ptr1;
            sdesc.nextInChain = &src.chain;
            ctx->surface = wgpuInstanceCreateSurface(ctx->instance, &sdesc);
        }
        if (!ctx->surface) goto fail;
    }

    memset(&adapter_opts, 0, sizeof(adapter_opts));
    adapter_opts.compatibleSurface = ctx->surface;
    adapter_opts.powerPreference = WGPUPowerPreference_HighPerformance;
    memset(&adapter_st, 0, sizeof(adapter_st));
    memset(&adapter_cb, 0, sizeof(adapter_cb));
    adapter_cb.mode = WGPUCallbackMode_AllowSpontaneous;
    adapter_cb.callback = on_adapter_ready;
    adapter_cb.userdata1 = &adapter_st;
    wgpuInstanceRequestAdapter(ctx->instance, &adapter_opts, adapter_cb);
    if (!adapter_st.adapter) {
        /* Retry allowing fallback/software adapter (e.g. Lavapipe / WARP). */
        adapter_opts.forceFallbackAdapter = 1;
        memset(&adapter_st, 0, sizeof(adapter_st));
        wgpuInstanceRequestAdapter(ctx->instance, &adapter_opts, adapter_cb);
    }
    if (!adapter_st.adapter) goto fail;
    ctx->adapter = adapter_st.adapter;

    memset(&dev_desc, 0, sizeof(dev_desc));
    dev_desc.label = wgpu_str("npl_ui_device");
    memset(&dev_st, 0, sizeof(dev_st));
    memset(&dev_cb, 0, sizeof(dev_cb));
    dev_cb.mode = WGPUCallbackMode_AllowSpontaneous;
    dev_cb.callback = on_device_ready;
    dev_cb.userdata1 = &dev_st;
    wgpuAdapterRequestDevice(ctx->adapter, &dev_desc, dev_cb);
    if (!dev_st.device) goto fail;
    ctx->device = dev_st.device;
    ctx->queue = wgpuDeviceGetQueue(ctx->device);

    ctx->format = WGPUTextureFormat_RGBA8Unorm;
    if (ctx->surface) {
        WGPUSurfaceCapabilities caps;
        memset(&caps, 0, sizeof(caps));
        if (wgpuSurfaceGetCapabilities(ctx->surface, ctx->adapter, &caps) == WGPUStatus_Success &&
            caps.formatCount > 0) {
            size_t i;
            ctx->format = caps.formats[0];
            for (i = 0; i < caps.formatCount; i++) {
                if (caps.formats[i] == WGPUTextureFormat_BGRA8Unorm ||
                    caps.formats[i] == WGPUTextureFormat_RGBA8Unorm) {
                    ctx->format = caps.formats[i];
                    break;
                }
            }
            wgpuSurfaceCapabilitiesFreeMembers(caps);
        }
        configure_surface(ctx, ctx->width, ctx->height);
    } else {
        if (create_offscreen_target(ctx, ctx->width, ctx->height) != 0) goto fail;
    }

    if (create_pipelines(ctx) != 0) goto fail;
    return ctx;

fail:
    wgpu_destroy_ctx(ctx);
    return NULL;
}

static NplUiGpuContext *wgpu_create_surface_ctx(const NplUiNativeSurface *s,
                                                uint32_t w, uint32_t h)
{
    return wgpu_create_common(s, w, h, 0);
}

static NplUiGpuContext *wgpu_create_headless_ctx(uint32_t w, uint32_t h)
{
    return wgpu_create_common(NULL, w, h, 1);
}

static int wgpu_resize(NplUiGpuContext *ctx, uint32_t w, uint32_t h)
{
    if (!ctx || w == 0 || h == 0) return -1;
    ctx->width = w;
    ctx->height = h;
    if (ctx->surface) {
        configure_surface(ctx, w, h);
        return 0;
    }
    return create_offscreen_target(ctx, w, h);
}

static int wgpu_upload_atlas(NplUiGpuContext *ctx, const uint8_t *rgba_pixels,
                             uint32_t w, uint32_t h)
{
    WGPUTexelCopyTextureInfo dst;
    WGPUTexelCopyBufferLayout layout;
    WGPUExtent3D ext;
    if (!ctx || !rgba_pixels || w == 0 || h == 0) return -1;
    if (ensure_atlas_texture(ctx, w, h) != 0) return -1;

    memset(&dst, 0, sizeof(dst));
    dst.texture = ctx->atlas_tex;
    memset(&layout, 0, sizeof(layout));
    layout.bytesPerRow = w * 4;
    layout.rowsPerImage = h;
    ext.width = w;
    ext.height = h;
    ext.depthOrArrayLayers = 1;
    wgpuQueueWriteTexture(ctx->queue, &dst, rgba_pixels, (size_t)w * h * 4,
                          &layout, &ext);
    return 0;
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

static int parse_draw_cmds(NplUiGpuContext *ctx, const uint8_t *bytes,
                           size_t len, float clear_rgba[4])
{
    size_t pos = 0;
    float clip_stack[UI_WGPU_MAX_CLIP_DEPTH][4];
    int clip_depth = 0;

    ctx->quads_len = 0;
    ctx->glyphs_len = 0;
    ctx->icons_len = 0;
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
        } else if (op == NPL_UI_CMD_ICON) {
            NplUiIconWire wi;
            WgpuIconInstance ii;
            if (pos + sizeof(wi) > len) break;
            memcpy(&wi, bytes + pos, sizeof(wi));
            pos += sizeof(wi);
            if (ctx->icons_len >= ctx->icons_cap) {
                size_t ncap = ctx->icons_cap ? ctx->icons_cap * 2 : 256;
                WgpuIconInstance *ni = (WgpuIconInstance *)realloc(
                    ctx->icons, ncap * sizeof(*ni));
                if (!ni) return -1;
                ctx->icons = ni;
                ctx->icons_cap = ncap;
            }
            memset(&ii, 0, sizeof(ii));
            ii.x = wi.x; ii.y = wi.y; ii.w = wi.w; ii.h = wi.h;
            ii.color_rgba = wi.color_rgba;
            ii.icon_id = wi.icon_id;
            ii.stroke = wi.stroke;
            if (clip_depth > 0) {
                ii.clip_x = clip_stack[clip_depth - 1][0];
                ii.clip_y = clip_stack[clip_depth - 1][1];
                ii.clip_w = clip_stack[clip_depth - 1][2];
                ii.clip_h = clip_stack[clip_depth - 1][3];
            } else {
                ii.clip_w = -1.0f;
                ii.clip_h = -1.0f;
            }
            if (push_batch(ctx, 2, (uint32_t)ctx->icons_len) != 0) return -1;
            ctx->icons[ctx->icons_len++] = ii;
        } else {
            break;
        }
    }
    return 0;
}

static int ensure_storage_buffer(WGPUDevice device, WGPUBuffer *buf,
                                 size_t *cap, size_t needed, const char *label)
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
    bd.usage = WGPUBufferUsage_Storage | WGPUBufferUsage_CopyDst;
    *buf = wgpuDeviceCreateBuffer(device, &bd);
    if (!*buf) {
        *cap = 0;
        return -1;
    }
    *cap = alloc_size;
    return 0;
}

static int wgpu_submit_frame(NplUiGpuContext *ctx, const uint8_t *cmd_bytes,
                             size_t cmd_len, float logical_w, float logical_h,
                             float scale)
{
    float clear_rgba[4];
    WgpuUniforms uniforms;
    WGPUSurfaceTexture surf_tex;
    WGPUTextureView target_view = NULL;
    WGPUCommandEncoder enc;
    WGPURenderPassColorAttachment color_att;
    WGPURenderPassDescriptor rp_desc;
    WGPURenderPassEncoder pass;
    WGPUBindGroup quad_bg = NULL;
    WGPUBindGroup glyph_bg = NULL;
    WGPUBindGroup icon_bg = NULL;
    WGPUCommandBuffer cmd_buf;
    size_t i;

    if (!ctx) return -1;
    if (parse_draw_cmds(ctx, cmd_bytes, cmd_len, clear_rgba) != 0) return -1;

    uniforms.viewport_w = logical_w > 0.0f ? logical_w : (float)ctx->width;
    uniforms.viewport_h = logical_h > 0.0f ? logical_h : (float)ctx->height;
    uniforms.scale = scale > 0.0f ? scale : 1.0f;
    uniforms.pad = 0.0f;
    wgpuQueueWriteBuffer(ctx->queue, ctx->uniform_buf, 0, &uniforms, sizeof(uniforms));

    if (ctx->quads_len > 0) {
        size_t bytes = ctx->quads_len * sizeof(NplUiQuadInstance);
        WGPUBindGroupEntry entries[2];
        WGPUBindGroupDescriptor bgd;
        if (ensure_storage_buffer(ctx->device, &ctx->quad_buf, &ctx->quad_buf_cap,
                                  bytes, "npl_ui_quads") != 0) return -1;
        wgpuQueueWriteBuffer(ctx->queue, ctx->quad_buf, 0, ctx->quads, bytes);

        memset(entries, 0, sizeof(entries));
        entries[0].binding = 0;
        entries[0].buffer = ctx->uniform_buf;
        entries[0].size = sizeof(WgpuUniforms);
        entries[1].binding = 1;
        entries[1].buffer = ctx->quad_buf;
        entries[1].size = bytes;
        memset(&bgd, 0, sizeof(bgd));
        bgd.layout = ctx->quad_bgl;
        bgd.entryCount = 2;
        bgd.entries = entries;
        quad_bg = wgpuDeviceCreateBindGroup(ctx->device, &bgd);
    }

    if (ctx->glyphs_len > 0) {
        size_t bytes = ctx->glyphs_len * sizeof(WgpuGlyphInstance);
        WGPUBindGroupEntry entries[4];
        WGPUBindGroupDescriptor bgd;
        if (ensure_storage_buffer(ctx->device, &ctx->glyph_buf, &ctx->glyph_buf_cap,
                                  bytes, "npl_ui_glyphs") != 0) {
            if (quad_bg) wgpuBindGroupRelease(quad_bg);
            return -1;
        }
        wgpuQueueWriteBuffer(ctx->queue, ctx->glyph_buf, 0, ctx->glyphs, bytes);

        memset(entries, 0, sizeof(entries));
        entries[0].binding = 0;
        entries[0].buffer = ctx->uniform_buf;
        entries[0].size = sizeof(WgpuUniforms);
        entries[1].binding = 1;
        entries[1].buffer = ctx->glyph_buf;
        entries[1].size = bytes;
        entries[2].binding = 2;
        entries[2].textureView = ctx->atlas_view;
        entries[3].binding = 3;
        entries[3].sampler = ctx->atlas_sampler;
        memset(&bgd, 0, sizeof(bgd));
        bgd.layout = ctx->glyph_bgl;
        bgd.entryCount = 4;
        bgd.entries = entries;
        glyph_bg = wgpuDeviceCreateBindGroup(ctx->device, &bgd);
    }

    if (ctx->icons_len > 0) {
        size_t bytes = ctx->icons_len * sizeof(WgpuIconInstance);
        WGPUBindGroupEntry entries[2];
        WGPUBindGroupDescriptor bgd;
        if (ensure_storage_buffer(ctx->device, &ctx->icon_buf, &ctx->icon_buf_cap,
                                  bytes, "npl_ui_icons") != 0) {
            if (quad_bg) wgpuBindGroupRelease(quad_bg);
            if (glyph_bg) wgpuBindGroupRelease(glyph_bg);
            return -1;
        }
        wgpuQueueWriteBuffer(ctx->queue, ctx->icon_buf, 0, ctx->icons, bytes);
        memset(entries, 0, sizeof(entries));
        entries[0].binding = 0;
        entries[0].buffer = ctx->uniform_buf;
        entries[0].size = sizeof(WgpuUniforms);
        entries[1].binding = 1;
        entries[1].buffer = ctx->icon_buf;
        entries[1].size = bytes;
        memset(&bgd, 0, sizeof(bgd));
        bgd.layout = ctx->icon_bgl;
        bgd.entryCount = 2;
        bgd.entries = entries;
        icon_bg = wgpuDeviceCreateBindGroup(ctx->device, &bgd);
    }

    memset(&surf_tex, 0, sizeof(surf_tex));
    if (ctx->surface) {
        wgpuSurfaceGetCurrentTexture(ctx->surface, &surf_tex);
        if (surf_tex.status != WGPUSurfaceGetCurrentTextureStatus_SuccessOptimal &&
            surf_tex.status != WGPUSurfaceGetCurrentTextureStatus_SuccessSuboptimal) {
            if (surf_tex.texture) wgpuTextureRelease(surf_tex.texture);
            configure_surface(ctx, ctx->width, ctx->height);
            if (quad_bg) wgpuBindGroupRelease(quad_bg);
            if (glyph_bg) wgpuBindGroupRelease(glyph_bg);
            if (icon_bg) wgpuBindGroupRelease(icon_bg);
            return 0;
        }
        target_view = wgpuTextureCreateView(surf_tex.texture, NULL);
    } else {
        target_view = ctx->offscreen_view;
    }

    enc = wgpuDeviceCreateCommandEncoder(ctx->device, NULL);
    memset(&color_att, 0, sizeof(color_att));
    color_att.view = target_view;
    color_att.depthSlice = WGPU_DEPTH_SLICE_UNDEFINED;
    color_att.loadOp = WGPULoadOp_Clear;
    color_att.storeOp = WGPUStoreOp_Store;
    color_att.clearValue.r = clear_rgba[0];
    color_att.clearValue.g = clear_rgba[1];
    color_att.clearValue.b = clear_rgba[2];
    color_att.clearValue.a = clear_rgba[3];

    memset(&rp_desc, 0, sizeof(rp_desc));
    rp_desc.colorAttachmentCount = 1;
    rp_desc.colorAttachments = &color_att;

    pass = wgpuCommandEncoderBeginRenderPass(enc, &rp_desc);
    for (i = 0; i < ctx->batches_len; i++) {
        WgpuBatch b = ctx->batches[i];
        if (b.kind == 0 && quad_bg) {
            wgpuRenderPassEncoderSetPipeline(pass, ctx->quad_pipeline);
            wgpuRenderPassEncoderSetBindGroup(pass, 0, quad_bg, 0, NULL);
            wgpuRenderPassEncoderDraw(pass, 6, b.count, 0, b.first);
        } else if (b.kind == 1 && glyph_bg) {
            wgpuRenderPassEncoderSetPipeline(pass, ctx->glyph_pipeline);
            wgpuRenderPassEncoderSetBindGroup(pass, 0, glyph_bg, 0, NULL);
            wgpuRenderPassEncoderDraw(pass, 6, b.count, 0, b.first);
        } else if (b.kind == 2 && icon_bg) {
            wgpuRenderPassEncoderSetPipeline(pass, ctx->icon_pipeline);
            wgpuRenderPassEncoderSetBindGroup(pass, 0, icon_bg, 0, NULL);
            wgpuRenderPassEncoderDraw(pass, 6, b.count, 0, b.first);
        }
    }
    wgpuRenderPassEncoderEnd(pass);
    wgpuRenderPassEncoderRelease(pass);

    cmd_buf = wgpuCommandEncoderFinish(enc, NULL);
    wgpuCommandEncoderRelease(enc);
    wgpuQueueSubmit(ctx->queue, 1, &cmd_buf);
    wgpuCommandBufferRelease(cmd_buf);

    if (ctx->surface) {
        wgpuSurfacePresent(ctx->surface);
        wgpuTextureViewRelease(target_view);
        wgpuTextureRelease(surf_tex.texture);
    } else {
        wgpuDevicePoll(ctx->device, 1, NULL);
    }

    if (quad_bg) wgpuBindGroupRelease(quad_bg);
    if (glyph_bg) wgpuBindGroupRelease(glyph_bg);
    if (icon_bg) wgpuBindGroupRelease(icon_bg);
    return 0;
}

static int wgpu_readback_rgba(NplUiGpuContext *ctx, uint8_t *out_rgba,
                              size_t out_len)
{
    uint32_t unpadded_bpr;
    uint32_t padded_bpr;
    size_t buf_size;
    WGPUBufferDescriptor bd;
    WGPUBuffer staging;
    WGPUCommandEncoder enc;
    WGPUTexelCopyTextureInfo src;
    WGPUTexelCopyBufferInfo dst;
    WGPUExtent3D ext;
    WGPUCommandBuffer cmd;
    WGPUBufferMapCallbackInfo mcb;
    MapReqState mst;
    const uint8_t *mapped;
    uint32_t y;

    if (!ctx || !ctx->offscreen_tex || !out_rgba) return -1;
    unpadded_bpr = ctx->width * 4;
    if (out_len < (size_t)unpadded_bpr * ctx->height) return -1;
    padded_bpr = (unpadded_bpr + 255u) & ~255u;
    buf_size = (size_t)padded_bpr * ctx->height;

    memset(&bd, 0, sizeof(bd));
    bd.label = wgpu_str("npl_ui_readback");
    bd.size = buf_size;
    bd.usage = WGPUBufferUsage_CopyDst | WGPUBufferUsage_MapRead;
    staging = wgpuDeviceCreateBuffer(ctx->device, &bd);
    if (!staging) return -1;

    enc = wgpuDeviceCreateCommandEncoder(ctx->device, NULL);
    memset(&src, 0, sizeof(src));
    src.texture = ctx->offscreen_tex;
    memset(&dst, 0, sizeof(dst));
    dst.buffer = staging;
    dst.layout.bytesPerRow = padded_bpr;
    dst.layout.rowsPerImage = ctx->height;
    ext.width = ctx->width;
    ext.height = ctx->height;
    ext.depthOrArrayLayers = 1;
    wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &ext);
    cmd = wgpuCommandEncoderFinish(enc, NULL);
    wgpuCommandEncoderRelease(enc);
    wgpuQueueSubmit(ctx->queue, 1, &cmd);
    wgpuCommandBufferRelease(cmd);

    memset(&mst, 0, sizeof(mst));
    memset(&mcb, 0, sizeof(mcb));
    mcb.mode = WGPUCallbackMode_AllowSpontaneous;
    mcb.callback = on_buffer_mapped;
    mcb.userdata1 = &mst;
    wgpuBufferMapAsync(staging, WGPUMapMode_Read, 0, buf_size, mcb);
    wgpuDevicePoll(ctx->device, 1, NULL);

    if (!mst.done || mst.status != WGPUMapAsyncStatus_Success) {
        wgpuBufferRelease(staging);
        return -1;
    }

    mapped = (const uint8_t *)wgpuBufferGetConstMappedRange(staging, 0, buf_size);
    if (!mapped) {
        wgpuBufferUnmap(staging);
        wgpuBufferRelease(staging);
        return -1;
    }

    for (y = 0; y < ctx->height; y++) {
        memcpy(out_rgba + (size_t)y * unpadded_bpr,
               mapped + (size_t)y * padded_bpr, unpadded_bpr);
    }

    wgpuBufferUnmap(staging);
    wgpuBufferRelease(staging);
    return (int)((size_t)unpadded_bpr * ctx->height);
}

static const NplUiGpuBackend g_wgpu_backend = {
    "wgpu-native",
    wgpu_create_surface_ctx,
    wgpu_create_headless_ctx,
    wgpu_destroy_ctx,
    wgpu_resize,
    wgpu_upload_atlas,
    wgpu_submit_frame,
    wgpu_readback_rgba
};

const NplUiGpuBackend *npl_ui_gpu_wgpu_backend(void)
{
    return &g_wgpu_backend;
}
