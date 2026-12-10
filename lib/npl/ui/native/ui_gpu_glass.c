/*
 * ui_gpu_glass.c — LiquidGlass compositing for the wgpu-native backend.
 *
 * When the DrawCmd stream contains glass quads the scene is rendered into an
 * offscreen target, blurred with a three-level Kawase dual filter, then
 * composited to the swapchain/readback target with blit + glass passes.
 */

#include "ui_gpu_internal.h"

#include <stdlib.h>
#include <string.h>

#define GLASS_PARAM_SLOT 256

static void release_texture(WGPUTexture *tex, WGPUTextureView *view)
{
    if (*view) { wgpuTextureViewRelease(*view); *view = NULL; }
    if (*tex) { wgpuTextureRelease(*tex); *tex = NULL; }
}

static int create_target_texture(NplUiGpuContext *ctx, WGPUTexture *tex,
                                 WGPUTextureView *view, uint32_t w, uint32_t h,
                                 const char *label)
{
    WGPUTextureDescriptor td;
    memset(&td, 0, sizeof(td));
    td.label = wgpu_str(label);
    td.usage = WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding;
    td.dimension = WGPUTextureDimension_2D;
    td.size.width = w;
    td.size.height = h;
    td.size.depthOrArrayLayers = 1;
    td.format = ctx->format;
    td.mipLevelCount = 1;
    td.sampleCount = 1;
    *tex = wgpuDeviceCreateTexture(ctx->device, &td);
    if (!*tex) return -1;
    *view = wgpuTextureCreateView(*tex, NULL);
    return *view ? 0 : -1;
}

static int ensure_scene(NplUiGpuContext *ctx, uint32_t w, uint32_t h)
{
    if (ctx->scene_view && ctx->scene_w == w && ctx->scene_h == h) return 0;
    release_texture(&ctx->scene_tex, &ctx->scene_view);
    if (create_target_texture(ctx, &ctx->scene_tex, &ctx->scene_view, w, h,
                              "npl_ui_scene") != 0) {
        return -1;
    }
    ctx->scene_w = w;
    ctx->scene_h = h;
    return 0;
}

static int ensure_blur(NplUiGpuContext *ctx, uint32_t w, uint32_t h)
{
    int i;
    for (i = 0; i < 3; i++) {
        uint32_t bw = w >> (i + 1);
        uint32_t bh = h >> (i + 1);
        if (bw < 1) bw = 1;
        if (bh < 1) bh = 1;
        if (ctx->blur_view[i] && ctx->blur_w[i] == bw && ctx->blur_h[i] == bh) {
            continue;
        }
        release_texture(&ctx->blur_tex[i], &ctx->blur_view[i]);
        if (create_target_texture(ctx, &ctx->blur_tex[i], &ctx->blur_view[i],
                                  bw, bh, "npl_ui_blur") != 0) {
            return -1;
        }
        ctx->blur_w[i] = bw;
        ctx->blur_h[i] = bh;
    }
    return 0;
}

static int ensure_sampler(NplUiGpuContext *ctx)
{
    WGPUSamplerDescriptor sd;
    if (ctx->blur_sampler) return 0;
    memset(&sd, 0, sizeof(sd));
    sd.label = wgpu_str("npl_ui_blur_sampler");
    sd.addressModeU = WGPUAddressMode_ClampToEdge;
    sd.addressModeV = WGPUAddressMode_ClampToEdge;
    sd.addressModeW = WGPUAddressMode_ClampToEdge;
    sd.magFilter = WGPUFilterMode_Linear;
    sd.minFilter = WGPUFilterMode_Linear;
    sd.mipmapFilter = WGPUMipmapFilterMode_Nearest;
    sd.lodMaxClamp = 1.0f;
    sd.maxAnisotropy = 1;
    ctx->blur_sampler = wgpuDeviceCreateSampler(ctx->device, &sd);
    return ctx->blur_sampler ? 0 : -1;
}

int npl_ui_gpu_glass_ensure(NplUiGpuContext *ctx, uint32_t w, uint32_t h)
{
    if (!ctx || w == 0 || h == 0) return -1;
    if (ensure_scene(ctx, w, h) != 0) return -1;
    if (ensure_blur(ctx, w, h) != 0) return -1;
    return ensure_sampler(ctx);
}

typedef struct {
    float texel_x;
    float texel_y;
    float mode;
    float pad;
} GlassBlurParams;

static int run_blur_pass(NplUiGpuContext *ctx, WGPUCommandEncoder enc,
                         WGPUTextureView dst, WGPUTextureView src,
                         uint32_t src_w, uint32_t src_h, float mode,
                         uint32_t slot)
{
    GlassBlurParams params;
    WGPUBindGroupEntry entries[3];
    WGPUBindGroupDescriptor bgd;
    WGPUBindGroup bg;
    WGPURenderPassColorAttachment att;
    WGPURenderPassDescriptor rpd;
    WGPURenderPassEncoder pass;

    params.texel_x = 1.0f / (float)src_w;
    params.texel_y = 1.0f / (float)src_h;
    params.mode = mode;
    params.pad = 0.0f;
    wgpuQueueWriteBuffer(ctx->queue, ctx->blur_param_buf,
                         (uint64_t)slot * GLASS_PARAM_SLOT, &params,
                         sizeof(params));

    memset(entries, 0, sizeof(entries));
    entries[0].binding = 0;
    entries[0].buffer = ctx->blur_param_buf;
    entries[0].offset = (uint64_t)slot * GLASS_PARAM_SLOT;
    entries[0].size = sizeof(params);
    entries[1].binding = 1;
    entries[1].textureView = src;
    entries[2].binding = 2;
    entries[2].sampler = ctx->blur_sampler;
    memset(&bgd, 0, sizeof(bgd));
    bgd.layout = ctx->kawase_bgl;
    bgd.entryCount = 3;
    bgd.entries = entries;
    bg = wgpuDeviceCreateBindGroup(ctx->device, &bgd);
    if (!bg) return -1;

    memset(&att, 0, sizeof(att));
    att.view = dst;
    att.depthSlice = WGPU_DEPTH_SLICE_UNDEFINED;
    att.loadOp = WGPULoadOp_Clear;
    att.storeOp = WGPUStoreOp_Store;
    att.clearValue.r = 0.0;
    att.clearValue.g = 0.0;
    att.clearValue.b = 0.0;
    att.clearValue.a = 0.0;
    memset(&rpd, 0, sizeof(rpd));
    rpd.colorAttachmentCount = 1;
    rpd.colorAttachments = &att;
    pass = wgpuCommandEncoderBeginRenderPass(enc, &rpd);
    wgpuRenderPassEncoderSetPipeline(pass, ctx->kawase_pipeline);
    wgpuRenderPassEncoderSetBindGroup(pass, 0, bg, 0, NULL);
    wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    wgpuRenderPassEncoderEnd(pass);
    wgpuRenderPassEncoderRelease(pass);
    wgpuBindGroupRelease(bg);
    return 0;
}

int npl_ui_gpu_glass_composite(NplUiGpuContext *ctx, WGPUCommandEncoder enc,
                               WGPUTextureView target_view,
                               const float clear_rgba[4])
{
    WGPUBindGroupEntry blit_entries[3];
    WGPUBindGroupDescriptor bgd;
    WGPUBindGroup blit_bg = NULL;
    WGPUBindGroup glass_bg = NULL;
    WGPUBindGroup material_bg = NULL;
    WGPURenderPassColorAttachment att;
    WGPURenderPassDescriptor rpd;
    WGPURenderPassEncoder pass;
    uint32_t w, h;

    if (!ctx || !enc || !target_view) return -1;
    w = ctx->scene_w;
    h = ctx->scene_h;

    if (!ctx->blur_param_buf || ctx->blur_param_cap < 5 * GLASS_PARAM_SLOT) {
        WGPUBufferDescriptor bd;
        if (ctx->blur_param_buf) wgpuBufferRelease(ctx->blur_param_buf);
        memset(&bd, 0, sizeof(bd));
        bd.label = wgpu_str("npl_ui_blur_params");
        bd.size = 5 * GLASS_PARAM_SLOT;
        bd.usage = WGPUBufferUsage_Uniform | WGPUBufferUsage_CopyDst;
        ctx->blur_param_buf = wgpuDeviceCreateBuffer(ctx->device, &bd);
        if (!ctx->blur_param_buf) return -1;
        ctx->blur_param_cap = bd.size;
    }

    /* Down: scene -> half -> quarter -> eighth. */
    if (run_blur_pass(ctx, enc, ctx->blur_view[0], ctx->scene_view, w, h,
                      0.0f, 0) != 0) return -1;
    if (run_blur_pass(ctx, enc, ctx->blur_view[1], ctx->blur_view[0],
                      ctx->blur_w[0], ctx->blur_h[0], 0.0f, 1) != 0) return -1;
    if (run_blur_pass(ctx, enc, ctx->blur_view[2], ctx->blur_view[1],
                      ctx->blur_w[1], ctx->blur_h[1], 0.0f, 2) != 0) return -1;
    /* Up: eighth -> quarter -> half. */
    if (run_blur_pass(ctx, enc, ctx->blur_view[1], ctx->blur_view[2],
                      ctx->blur_w[2], ctx->blur_h[2], 1.0f, 3) != 0) return -1;
    if (run_blur_pass(ctx, enc, ctx->blur_view[0], ctx->blur_view[1],
                      ctx->blur_w[1], ctx->blur_h[1], 1.0f, 4) != 0) return -1;

    if (ctx->glasses_len > 0) {
        size_t bytes = ctx->glasses_len * sizeof(WgpuGlassInstance);
        if (npl_ui_gpu_ensure_buffer(ctx->device, &ctx->glass_buf,
                                     &ctx->glass_buf_cap, bytes,
                                     WGPUBufferUsage_Storage,
                                     "npl_ui_glasses") != 0) return -1;
        wgpuQueueWriteBuffer(ctx->queue, ctx->glass_buf, 0, ctx->glasses, bytes);
    }

    if (ctx->material_cmds_len > 0) {
        size_t bytes = ctx->material_cmds_len * sizeof(NplUiMaterialInstance);
        WGPUBindGroupEntry mentries[4];
        if (npl_ui_gpu_ensure_buffer(ctx->device, &ctx->material_buf,
                                     &ctx->material_buf_cap, bytes,
                                     WGPUBufferUsage_Storage,
                                     "npl_ui_materials") != 0) return -1;
        wgpuQueueWriteBuffer(ctx->queue, ctx->material_buf, 0,
                             ctx->material_cmds, bytes);
        memset(mentries, 0, sizeof(mentries));
        mentries[0].binding = 0;
        mentries[0].buffer = ctx->uniform_buf;
        mentries[0].size = 16;
        mentries[1].binding = 1;
        mentries[1].buffer = ctx->material_buf;
        mentries[1].size = bytes;
        mentries[2].binding = 2;
        mentries[2].textureView = ctx->blur_view[0];
        mentries[3].binding = 3;
        mentries[3].sampler = ctx->material_sampler;
        memset(&bgd, 0, sizeof(bgd));
        bgd.layout = ctx->material_bgl;
        bgd.entryCount = 4;
        bgd.entries = mentries;
        material_bg = wgpuDeviceCreateBindGroup(ctx->device, &bgd);
        if (!material_bg) { wgpuBindGroupRelease(blit_bg); return -1; }
    }

    memset(blit_entries, 0, sizeof(blit_entries));
    blit_entries[0].binding = 0;
    blit_entries[0].buffer = ctx->uniform_buf;
    blit_entries[0].size = 16;
    blit_entries[1].binding = 1;
    blit_entries[1].textureView = ctx->scene_view;
    blit_entries[2].binding = 2;
    blit_entries[2].sampler = ctx->blur_sampler;
    memset(&bgd, 0, sizeof(bgd));
    bgd.layout = ctx->blit_bgl;
    bgd.entryCount = 3;
    bgd.entries = blit_entries;
    blit_bg = wgpuDeviceCreateBindGroup(ctx->device, &bgd);
    if (!blit_bg) return -1;

    if (ctx->glasses_len > 0) {
        WGPUBindGroupEntry gentries[4];
        memset(gentries, 0, sizeof(gentries));
        gentries[0].binding = 0;
        gentries[0].buffer = ctx->uniform_buf;
        gentries[0].size = 16;
        gentries[1].binding = 1;
        gentries[1].buffer = ctx->glass_buf;
        gentries[1].size = ctx->glasses_len * sizeof(WgpuGlassInstance);
        gentries[2].binding = 2;
        gentries[2].textureView = ctx->blur_view[0];
        gentries[3].binding = 3;
        gentries[3].sampler = ctx->blur_sampler;
        memset(&bgd, 0, sizeof(bgd));
        bgd.layout = ctx->glass_bgl;
        bgd.entryCount = 4;
        bgd.entries = gentries;
        glass_bg = wgpuDeviceCreateBindGroup(ctx->device, &bgd);
        if (!glass_bg) { wgpuBindGroupRelease(blit_bg); return -1; }
    }

    memset(&att, 0, sizeof(att));
    att.view = target_view;
    att.depthSlice = WGPU_DEPTH_SLICE_UNDEFINED;
    att.loadOp = WGPULoadOp_Clear;
    att.storeOp = WGPUStoreOp_Store;
    att.clearValue.r = clear_rgba[0];
    att.clearValue.g = clear_rgba[1];
    att.clearValue.b = clear_rgba[2];
    att.clearValue.a = clear_rgba[3];
    memset(&rpd, 0, sizeof(rpd));
    rpd.colorAttachmentCount = 1;
    rpd.colorAttachments = &att;
    pass = wgpuCommandEncoderBeginRenderPass(enc, &rpd);
    wgpuRenderPassEncoderSetPipeline(pass, ctx->blit_pipeline);
    wgpuRenderPassEncoderSetBindGroup(pass, 0, blit_bg, 0, NULL);
    wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    if (glass_bg) {
        wgpuRenderPassEncoderSetPipeline(pass, ctx->glass_pipeline);
        wgpuRenderPassEncoderSetBindGroup(pass, 0, glass_bg, 0, NULL);
        wgpuRenderPassEncoderDraw(pass, 6, (uint32_t)ctx->glasses_len, 0, 0);
    }
    if (material_bg) {
        size_t mi;
        for (mi = 0; mi < ctx->material_cmds_len; mi++) {
            WGPURenderPipeline mp = npl_ui_gpu_material_pipeline(
                ctx, (uint32_t)ctx->material_ids[mi]);
            wgpuRenderPassEncoderSetPipeline(
                pass, mp ? mp : ctx->default_material_pipeline);
            wgpuRenderPassEncoderSetBindGroup(pass, 0, material_bg, 0, NULL);
            wgpuRenderPassEncoderDraw(pass, 6, 1, 0, 0);
        }
    }
    wgpuRenderPassEncoderEnd(pass);
    wgpuRenderPassEncoderRelease(pass);

    wgpuBindGroupRelease(blit_bg);
    if (glass_bg) wgpuBindGroupRelease(glass_bg);
    if (material_bg) wgpuBindGroupRelease(material_bg);
    return 0;
}
