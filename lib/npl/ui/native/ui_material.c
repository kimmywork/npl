/*
 * ui_material.c — dynamic WGSL materials.
 *
 * A material is a user fragment function `npl_material(in: MaterialIn)`.
 * The framework splices a vertex shader, the group(0) bindings (Uniforms,
 * material storage, backdrop texture/sampler), the MaterialIn struct and a
 * fragment wrapper around it.  Compilation is validated on a lazily created
 * headless probe device with wgpuDevicePushErrorScope, so invalid WGSL returns
 * a diagnostic string instead of crashing.  Rendering contexts build their own
 * pipelines lazily from the validated source (pipelines are per-device).
 */

#include "ui_gpu_internal.h"
#include "ui_shaders_embedded.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MATERIAL_MAX 64
#define MATERIAL_SRC_MAX (256u * 1024u)

typedef struct {
    int used;
    uint32_t gen;
    char *src;
    size_t len;
} MaterialEntry;

static MaterialEntry g_materials[MATERIAL_MAX];
static uint32_t g_material_gen = 1;

static const char *MATERIAL_PRELUDE =
    "struct Uniforms { viewport: vec2<f32>, scale: f32, pad: f32, };\n"
    "struct Material {\n"
    "  rect: vec4<f32>,\n"
    "  p0: vec4<f32>,\n"
    "  p1: vec4<f32>,\n"
    "  p2: vec4<f32>,\n"
    "  p3: vec4<f32>,\n"
    "  clip: vec4<f32>,\n"
    "};\n"
    "@group(0) @binding(0) var<uniform> u: Uniforms;\n"
    "@group(0) @binding(1) var<storage, read> materials: array<Material>;\n"
    "@group(0) @binding(2) var backdrop_tex: texture_2d<f32>;\n"
    "@group(0) @binding(3) var backdrop_samp: sampler;\n"
    "fn material_backdrop(uv: vec2<f32>) -> vec4<f32> {\n"
    "  return textureSampleLevel(backdrop_tex, backdrop_samp, uv, 0.0);\n"
    "}\n"
    "struct MaterialIn {\n"
    "  uv: vec2<f32>,\n"
    "  local: vec2<f32>,\n"
    "  size: vec2<f32>,\n"
    "  screen: vec2<f32>,\n"
    "  p0: vec4<f32>,\n"
    "  p1: vec4<f32>,\n"
    "  p2: vec4<f32>,\n"
    "  p3: vec4<f32>,\n"
    "};\n"
    "struct VsOut {\n"
    "  @builtin(position) pos: vec4<f32>,\n"
    "  @location(0) uv: vec2<f32>,\n"
    "  @location(1) local: vec2<f32>,\n"
    "  @location(2) size: vec2<f32>,\n"
    "  @location(3) screen: vec2<f32>,\n"
    "  @location(4) p0: vec4<f32>,\n"
    "  @location(5) p1: vec4<f32>,\n"
    "  @location(6) p2: vec4<f32>,\n"
    "  @location(7) p3: vec4<f32>,\n"
    "  @location(8) @interpolate(flat) idx: u32,\n"
    "};\n"
    "@vertex fn vs_main(@builtin(vertex_index) vid: u32,\n"
    "                   @builtin(instance_index) iid: u32) -> VsOut {\n"
    "  let m = materials[iid];\n"
    "  var corner = vec2<f32>(0.0, 0.0);\n"
    "  switch (vid) {\n"
    "    case 0u: { corner = vec2<f32>(0.0, 0.0); }\n"
    "    case 1u: { corner = vec2<f32>(1.0, 0.0); }\n"
    "    case 2u: { corner = vec2<f32>(0.0, 1.0); }\n"
    "    case 3u: { corner = vec2<f32>(1.0, 0.0); }\n"
    "    case 4u: { corner = vec2<f32>(1.0, 1.0); }\n"
    "    default: { corner = vec2<f32>(0.0, 1.0); }\n"
    "  }\n"
    "  let pos = m.rect.xy + corner * m.rect.zw;\n"
    "  let ndc = vec2<f32>((pos.x / u.viewport.x) * 2.0 - 1.0,\n"
    "                      1.0 - (pos.y / u.viewport.y) * 2.0);\n"
    "  var o: VsOut;\n"
    "  o.pos = vec4<f32>(ndc, 0.0, 1.0);\n"
    "  o.uv = corner;\n"
    "  o.local = corner * m.rect.zw;\n"
    "  o.size = m.rect.zw;\n"
    "  o.screen = pos;\n"
    "  o.p0 = m.p0;\n"
    "  o.p1 = m.p1;\n"
    "  o.p2 = m.p2;\n"
    "  o.p3 = m.p3;\n"
    "  o.idx = iid;\n"
    "  return o;\n"
    "}\n";

static const char *MATERIAL_WRAPPER =
    "@fragment fn fs_main(in: VsOut) -> @location(0) vec4<f32> {\n"
    "  let m = materials[in.idx];\n"
    "  if (m.clip.w >= 0.0) {\n"
    "    if (in.screen.x < m.clip.x || in.screen.y < m.clip.y ||\n"
    "        in.screen.x > m.clip.x + m.clip.z ||\n"
    "        in.screen.y > m.clip.y + m.clip.w) {\n"
    "      discard;\n"
    "    }\n"
    "  }\n"
    "  var mi: MaterialIn;\n"
    "  mi.uv = in.uv;\n"
    "  mi.local = in.local;\n"
    "  mi.size = in.size;\n"
    "  mi.screen = in.screen;\n"
    "  mi.p0 = in.p0;\n"
    "  mi.p1 = in.p1;\n"
    "  mi.p2 = in.p2;\n"
    "  mi.p3 = in.p3;\n"
    "  let c = npl_material(mi);\n"
    "  let a = clamp(c.a, 0.0, 1.0);\n"
    "  return vec4<f32>(c.rgb * a, a);\n"
    "}\n";

static const char *MATERIAL_DEFAULT_SRC =
    "fn npl_material(in: MaterialIn) -> vec4<f32> {\n"
    "  return vec4<f32>(in.p0.rgb, 1.0);\n"
    "}\n";

static char *assemble_source(const char *user, size_t user_len)
{
    size_t total = strlen(NPL_UI_COMMON_WGSL) + strlen(MATERIAL_PRELUDE) +
                   user_len + strlen(MATERIAL_WRAPPER) + 4;
    char *out = (char *)malloc(total);
    if (!out) return NULL;
    snprintf(out, total, "%s\n%s\n%s\n%s", NPL_UI_COMMON_WGSL,
             MATERIAL_PRELUDE, user, MATERIAL_WRAPPER);
    return out;
}

typedef struct {
    int done;
    WGPUErrorType type;
    char message[1024];
} MaterialError;

static void on_material_error(WGPUPopErrorScopeStatus status,
                              WGPUErrorType type, WGPUStringView message,
                              void *userdata1, void *userdata2)
{
    MaterialError *err = (MaterialError *)userdata1;
    size_t n;
    (void)status;
    (void)userdata2;
    err->type = type;
    err->message[0] = '\0';
    if (message.data) {
        n = message.length == WGPU_STRLEN ? strlen(message.data)
                                          : (size_t)message.length;
        if (n >= sizeof(err->message)) n = sizeof(err->message) - 1;
        memcpy(err->message, message.data, n);
        err->message[n] = '\0';
    }
    err->done = 1;
}

static void copy_diag(char *diag, size_t cap, const char *msg)
{
    if (!diag || cap == 0) return;
    if (!msg || !msg[0]) msg = "shader compilation failed";
    snprintf(diag, cap, "%s", msg);
}

static int build_pipeline(NplUiGpuContext *ctx, const char *user,
                          size_t user_len, WGPURenderPipeline *out,
                          char *diag, size_t diag_cap)
{
    WGPUBlendState blend;
    WGPUColorTargetState target;
    WGPUFragmentState frag;
    WGPURenderPipelineDescriptor rpd;
    WGPUErrorType err_type = WGPUErrorType_NoError;
    WGPUShaderModule mod = NULL;
    WGPURenderPipeline pipe = NULL;
    WGPUPopErrorScopeCallbackInfo pop;
    MaterialError err;
    char *full;

    if (!ctx || !out) return -1;
    *out = NULL;
    full = assemble_source(user, user_len);
    if (!full) {
        copy_diag(diag, diag_cap, "out of memory while assembling WGSL");
        return -1;
    }

    memset(&blend, 0, sizeof(blend));
    blend.color.operation = WGPUBlendOperation_Add;
    blend.color.srcFactor = WGPUBlendFactor_One;
    blend.color.dstFactor = WGPUBlendFactor_OneMinusSrcAlpha;
    blend.alpha.operation = WGPUBlendOperation_Add;
    blend.alpha.srcFactor = WGPUBlendFactor_One;
    blend.alpha.dstFactor = WGPUBlendFactor_OneMinusSrcAlpha;

    memset(&target, 0, sizeof(target));
    target.format = ctx->format;
    target.blend = &blend;
    target.writeMask = WGPUColorWriteMask_All;

    memset(&err, 0, sizeof(err));
    memset(&pop, 0, sizeof(pop));
    pop.mode = WGPUCallbackMode_AllowSpontaneous;
    pop.callback = on_material_error;
    pop.userdata1 = &err;

    wgpuDevicePushErrorScope(ctx->device, WGPUErrorFilter_Validation);
    mod = npl_ui_gpu_create_module(ctx->device, full, "npl_ui_material_user");
    if (mod) {
        memset(&frag, 0, sizeof(frag));
        frag.module = mod;
        frag.entryPoint = wgpu_str("fs_main");
        frag.targetCount = 1;
        frag.targets = &target;

        memset(&rpd, 0, sizeof(rpd));
        rpd.label = wgpu_str("npl_ui_material_pipeline");
        rpd.layout = ctx->material_pl;
        rpd.vertex.module = mod;
        rpd.vertex.entryPoint = wgpu_str("vs_main");
        rpd.primitive.topology = WGPUPrimitiveTopology_TriangleList;
        rpd.primitive.cullMode = WGPUCullMode_None;
        rpd.multisample.count = 1;
        rpd.multisample.mask = ~0u;
        rpd.fragment = &frag;
        pipe = wgpuDeviceCreateRenderPipeline(ctx->device, &rpd);
    }
    wgpuDevicePopErrorScope(ctx->device, pop);
    wgpuDevicePoll(ctx->device, 1, NULL);
    if (!err.done) wgpuDevicePoll(ctx->device, 1, NULL);
    err_type = err.type;
    if (mod) wgpuShaderModuleRelease(mod);
    free(full);

    if (err_type != WGPUErrorType_NoError) {
        if (pipe) { wgpuRenderPipelineRelease(pipe); pipe = NULL; }
        copy_diag(diag, diag_cap, err.message);
        return -1;
    }
    if (!pipe) {
        copy_diag(diag, diag_cap, err.message);
        return -1;
    }
    *out = pipe;
    return 0;
}

/* Lazily created validation device.  It is intentionally process-lifetime:
 * material compilation is a development-time API and this avoids dangling
 * device pointers when windows are closed and reopened. */
static NplUiGpuContext *probe_context(void)
{
    static NplUiGpuContext *probe = NULL;
    if (!probe) {
        const NplUiGpuBackend *backend = npl_ui_gpu_wgpu_backend();
        if (backend) probe = backend->create_headless_ctx(8, 8);
    }
    return probe;
}

int npl_ui_gpu_material_init(NplUiGpuContext *ctx)
{
    WGPUBindGroupLayoutEntry entries[4];
    WGPUBindGroupLayoutDescriptor bgl;
    WGPUBindGroupLayout layout;
    WGPUPipelineLayoutDescriptor pl;
    WGPUSamplerDescriptor sd;
    WGPUTextureDescriptor td;
    WGPUTexelCopyTextureInfo dst;
    WGPUTexelCopyBufferLayout layout_data;
    WGPUExtent3D ext;
    uint8_t white[4] = {255, 255, 255, 255};
    char diag[1024];

    if (!ctx) return -1;
    memset(entries, 0, sizeof(entries));
    entries[0].binding = 0;
    entries[0].visibility = WGPUShaderStage_Vertex | WGPUShaderStage_Fragment;
    entries[0].buffer.type = WGPUBufferBindingType_Uniform;
    entries[1].binding = 1;
    entries[1].visibility = WGPUShaderStage_Vertex | WGPUShaderStage_Fragment;
    entries[1].buffer.type = WGPUBufferBindingType_ReadOnlyStorage;
    entries[2].binding = 2;
    entries[2].visibility = WGPUShaderStage_Fragment;
    entries[2].texture.sampleType = WGPUTextureSampleType_Float;
    entries[2].texture.viewDimension = WGPUTextureViewDimension_2D;
    entries[3].binding = 3;
    entries[3].visibility = WGPUShaderStage_Fragment;
    entries[3].sampler.type = WGPUSamplerBindingType_Filtering;
    memset(&bgl, 0, sizeof(bgl));
    bgl.entryCount = 4;
    bgl.entries = entries;
    layout = wgpuDeviceCreateBindGroupLayout(ctx->device, &bgl);
    if (!layout) return -1;
    ctx->material_bgl = layout;

    memset(&pl, 0, sizeof(pl));
    pl.bindGroupLayoutCount = 1;
    pl.bindGroupLayouts = &layout;
    ctx->material_pl = wgpuDeviceCreatePipelineLayout(ctx->device, &pl);
    if (!ctx->material_pl) return -1;

    memset(&sd, 0, sizeof(sd));
    sd.addressModeU = WGPUAddressMode_ClampToEdge;
    sd.addressModeV = WGPUAddressMode_ClampToEdge;
    sd.addressModeW = WGPUAddressMode_ClampToEdge;
    sd.magFilter = WGPUFilterMode_Linear;
    sd.minFilter = WGPUFilterMode_Linear;
    sd.mipmapFilter = WGPUMipmapFilterMode_Nearest;
    sd.lodMaxClamp = 1.0f;
    sd.maxAnisotropy = 1;
    ctx->material_sampler = wgpuDeviceCreateSampler(ctx->device, &sd);
    if (!ctx->material_sampler) return -1;

    memset(&td, 0, sizeof(td));
    td.label = wgpu_str("npl_ui_material_dummy");
    td.usage = WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst;
    td.dimension = WGPUTextureDimension_2D;
    td.size.width = 1;
    td.size.height = 1;
    td.size.depthOrArrayLayers = 1;
    td.format = WGPUTextureFormat_RGBA8Unorm;
    td.mipLevelCount = 1;
    td.sampleCount = 1;
    ctx->material_dummy_tex = wgpuDeviceCreateTexture(ctx->device, &td);
    if (!ctx->material_dummy_tex) return -1;
    ctx->material_dummy_view = wgpuTextureCreateView(ctx->material_dummy_tex, NULL);
    if (!ctx->material_dummy_view) return -1;
    memset(&dst, 0, sizeof(dst));
    dst.texture = ctx->material_dummy_tex;
    memset(&layout_data, 0, sizeof(layout_data));
    layout_data.bytesPerRow = 4;
    layout_data.rowsPerImage = 1;
    ext.width = 1;
    ext.height = 1;
    ext.depthOrArrayLayers = 1;
    wgpuQueueWriteTexture(ctx->queue, &dst, white, 4, &layout_data, &ext);

    if (build_pipeline(ctx, MATERIAL_DEFAULT_SRC,
                       strlen(MATERIAL_DEFAULT_SRC),
                       &ctx->default_material_pipeline, diag,
                       sizeof(diag)) != 0) {
        return -1;
    }
    return 0;
}

static const MaterialEntry *find_entry(uint32_t id)
{
    if (id == 0 || id > MATERIAL_MAX) return NULL;
    {
        const MaterialEntry *e = &g_materials[id - 1];
        return e->used ? e : NULL;
    }
}

uint32_t npl_ui_material_compile(const char *src, uint32_t len,
                                 char *diag, size_t diag_cap)
{
    NplUiGpuContext *probe;
    WGPURenderPipeline pipe = NULL;
    char local[1024];
    uint32_t slot;

    if (!src || len == 0 || len > MATERIAL_SRC_MAX) {
        copy_diag(diag, diag_cap, "material source is empty or too large");
        return 0;
    }
    probe = probe_context();
    if (!probe) {
        copy_diag(diag, diag_cap, "no GPU device available for material compilation");
        return 0;
    }
    local[0] = '\0';
    if (build_pipeline(probe, src, len, &pipe, local, sizeof(local)) != 0) {
        copy_diag(diag, diag_cap, local);
        return 0;
    }
    wgpuRenderPipelineRelease(pipe);

    for (slot = 0; slot < MATERIAL_MAX; slot++) {
        MaterialEntry *e = &g_materials[slot];
        if (!e->used) {
            char *copy = (char *)malloc((size_t)len + 1);
            if (!copy) {
                copy_diag(diag, diag_cap, "out of memory for material source");
                return 0;
            }
            memcpy(copy, src, len);
            copy[len] = '\0';
            e->used = 1;
            e->gen = g_material_gen++;
            e->src = copy;
            e->len = len;
            return slot + 1;
        }
    }
    copy_diag(diag, diag_cap, "material table is full");
    return 0;
}

int npl_ui_material_reload(uint32_t id, const char *src, uint32_t len,
                           char *diag, size_t diag_cap)
{
    NplUiGpuContext *probe;
    WGPURenderPipeline pipe = NULL;
    MaterialEntry *e;
    char local[1024];
    char *copy;

    if (!src || len == 0 || len > MATERIAL_SRC_MAX) {
        copy_diag(diag, diag_cap, "material source is empty or too large");
        return -1;
    }
    e = (MaterialEntry *)find_entry(id);
    if (!e) {
        copy_diag(diag, diag_cap, "unknown material id");
        return -1;
    }
    probe = probe_context();
    if (!probe) {
        copy_diag(diag, diag_cap, "no GPU device available for material compilation");
        return -1;
    }
    local[0] = '\0';
    if (build_pipeline(probe, src, len, &pipe, local, sizeof(local)) != 0) {
        copy_diag(diag, diag_cap, local);
        return -1;
    }
    wgpuRenderPipelineRelease(pipe);
    copy = (char *)malloc((size_t)len + 1);
    if (!copy) {
        copy_diag(diag, diag_cap, "out of memory for material source");
        return -1;
    }
    memcpy(copy, src, len);
    copy[len] = '\0';
    free(e->src);
    e->src = copy;
    e->len = len;
    e->gen = g_material_gen++;
    return 0;
}

int npl_ui_material_destroy(uint32_t id)
{
    MaterialEntry *e = (MaterialEntry *)find_entry(id);
    if (!e) return -1;
    free(e->src);
    e->src = NULL;
    e->len = 0;
    e->used = 0;
    e->gen = g_material_gen++;
    return 0;
}

static int material_source(uint32_t id, const char **src, size_t *len,
                           uint32_t *gen)
{
    const MaterialEntry *e = find_entry(id);
    if (!e) return -1;
    *src = e->src;
    *len = e->len;
    *gen = e->gen;
    return 0;
}

WGPURenderPipeline npl_ui_gpu_material_pipeline(NplUiGpuContext *ctx,
                                                uint32_t id)
{
    const char *src;
    size_t len;
    uint32_t gen;
    WGPURenderPipeline pipe = NULL;
    char diag[1024];
    size_t i;

    if (!ctx) return NULL;
    if (id == 0 || material_source(id, &src, &len, &gen) != 0) {
        return ctx->default_material_pipeline;
    }
    for (i = 0; i < 64; i++) {
        if (ctx->material_pipes[i].pipeline &&
            ctx->material_pipes[i].id == id &&
            ctx->material_pipes[i].gen == gen) {
            return ctx->material_pipes[i].pipeline;
        }
    }
    if (build_pipeline(ctx, src, len, &pipe, diag, sizeof(diag)) != 0) {
        return ctx->default_material_pipeline;
    }
    for (i = 0; i < 64; i++) {
        if (!ctx->material_pipes[i].pipeline) {
            ctx->material_pipes[i].id = id;
            ctx->material_pipes[i].gen = gen;
            ctx->material_pipes[i].pipeline = pipe;
            return pipe;
        }
    }
    /* Table full: replace a deterministic slot. */
    i = id % 64;
    if (ctx->material_pipes[i].pipeline) {
        wgpuRenderPipelineRelease(ctx->material_pipes[i].pipeline);
    }
    ctx->material_pipes[i].id = id;
    ctx->material_pipes[i].gen = gen;
    ctx->material_pipes[i].pipeline = pipe;
    return pipe;
}
