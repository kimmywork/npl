/*
 * ui_gpu_pipelines.c — WGSL module loading and render pipeline construction
 * for the wgpu-native backend.  Shaders are embedded at build time by
 * cmake/embed_shaders.cmake; NPL_UI_SHADER_DIR overrides them from disk.
 */

#include "ui_gpu_internal.h"
#include "ui_shaders_embedded.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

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

/* Development override: NPL_UI_SHADER_DIR points at the shaders directory.  The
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

WGPUShaderModule npl_ui_gpu_create_module(WGPUDevice device, const char *code,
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

int npl_ui_gpu_create_pipelines(NplUiGpuContext *ctx)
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
        quad_mod = npl_ui_gpu_create_module(ctx->device,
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
        glyph_mod = npl_ui_gpu_create_module(ctx->device,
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

    /* Image pipeline: same instance layout as glyphs, but samples a separate
     * persistent RGBA texture per batch instead of the font atlas. */
    {
        WGPUShaderModule image_mod;
        memset(&pl_desc, 0, sizeof(pl_desc));
        pl_desc.bindGroupLayoutCount = 1;
        pl_desc.bindGroupLayouts = &ctx->glyph_bgl;
        pl = wgpuDeviceCreatePipelineLayout(ctx->device, &pl_desc);
        if (!pl) return -1;
        {
            char *src = load_shader_override("image.wgsl");
            image_mod = npl_ui_gpu_create_module(ctx->device,
                                           src ? src : NPL_UI_IMAGE_WGSL,
                                           "npl_ui_image_wgsl");
            free(src);
        }
        frag.module = image_mod;
        rp_desc.label = wgpu_str("npl_ui_image_pipeline");
        rp_desc.layout = pl;
        rp_desc.vertex.module = image_mod;
        ctx->image_pipeline = wgpuDeviceCreateRenderPipeline(ctx->device, &rp_desc);
        wgpuShaderModuleRelease(image_mod);
        wgpuPipelineLayoutRelease(pl);
        if (!ctx->image_pipeline) return -1;
    }

    /* Path mesh pipeline (CPU-tessellated triangles with coverage ramp) */
    {
        WGPUBindGroupLayoutEntry path_entries[1];
        WGPUShaderModule path_mod;
        WGPUVertexAttribute path_attrs[4];
        WGPUVertexBufferLayout path_layout;
        memset(path_entries, 0, sizeof(path_entries));
        path_entries[0].binding = 0;
        path_entries[0].visibility = WGPUShaderStage_Vertex | WGPUShaderStage_Fragment;
        path_entries[0].buffer.type = WGPUBufferBindingType_Uniform;
        memset(&bgl_desc, 0, sizeof(bgl_desc));
        bgl_desc.entryCount = 1;
        bgl_desc.entries = path_entries;
        ctx->path_bgl = wgpuDeviceCreateBindGroupLayout(ctx->device, &bgl_desc);
        if (!ctx->path_bgl) return -1;
        memset(&pl_desc, 0, sizeof(pl_desc));
        pl_desc.bindGroupLayoutCount = 1;
        pl_desc.bindGroupLayouts = &ctx->path_bgl;
        pl = wgpuDeviceCreatePipelineLayout(ctx->device, &pl_desc);
        {
            char *src = load_shader_override("path.wgsl");
            path_mod = npl_ui_gpu_create_module(ctx->device,
                                          src ? src : NPL_UI_PATH_WGSL,
                                          "npl_ui_path_wgsl");
            free(src);
        }
        memset(path_attrs, 0, sizeof(path_attrs));
        path_attrs[0].format = WGPUVertexFormat_Float32x2;
        path_attrs[0].offset = 0;
        path_attrs[0].shaderLocation = 0;
        path_attrs[1].format = WGPUVertexFormat_Float32;
        path_attrs[1].offset = 8;
        path_attrs[1].shaderLocation = 1;
        path_attrs[2].format = WGPUVertexFormat_Uint32;
        path_attrs[2].offset = 12;
        path_attrs[2].shaderLocation = 2;
        path_attrs[3].format = WGPUVertexFormat_Float32x4;
        path_attrs[3].offset = 16;
        path_attrs[3].shaderLocation = 3;
        memset(&path_layout, 0, sizeof(path_layout));
        path_layout.arrayStride = sizeof(WgpuPathVertex);
        path_layout.stepMode = WGPUVertexStepMode_Vertex;
        path_layout.attributeCount = 4;
        path_layout.attributes = path_attrs;
        memset(&frag, 0, sizeof(frag));
        frag.module = path_mod;
        frag.entryPoint = wgpu_str("fs_main");
        frag.targetCount = 1;
        frag.targets = &color_target;
        memset(&rp_desc, 0, sizeof(rp_desc));
        rp_desc.label = wgpu_str("npl_ui_path_pipeline");
        rp_desc.layout = pl;
        rp_desc.vertex.module = path_mod;
        rp_desc.vertex.entryPoint = wgpu_str("vs_main");
        rp_desc.vertex.bufferCount = 1;
        rp_desc.vertex.buffers = &path_layout;
        rp_desc.primitive.topology = WGPUPrimitiveTopology_TriangleList;
        rp_desc.primitive.frontFace = WGPUFrontFace_CCW;
        rp_desc.primitive.cullMode = WGPUCullMode_None;
        rp_desc.multisample.count = 1;
        rp_desc.multisample.mask = ~0u;
        rp_desc.fragment = &frag;
        ctx->path_pipeline = wgpuDeviceCreateRenderPipeline(ctx->device, &rp_desc);
        wgpuShaderModuleRelease(path_mod);
        wgpuPipelineLayoutRelease(pl);
        if (!ctx->path_pipeline) return -1;
    }

    /* Generic texture + sampler bind group layout (blit / kawase). */
    {
        WGPUBindGroupLayoutEntry tex_entries[3];
        WGPUBindGroupLayout tex_bgl;
        WGPUShaderModule mod;
        memset(tex_entries, 0, sizeof(tex_entries));
        tex_entries[0].binding = 0;
        tex_entries[0].visibility = WGPUShaderStage_Vertex | WGPUShaderStage_Fragment;
        tex_entries[0].buffer.type = WGPUBufferBindingType_Uniform;
        tex_entries[1].binding = 1;
        tex_entries[1].visibility = WGPUShaderStage_Fragment;
        tex_entries[1].texture.sampleType = WGPUTextureSampleType_Float;
        tex_entries[1].texture.viewDimension = WGPUTextureViewDimension_2D;
        tex_entries[2].binding = 2;
        tex_entries[2].visibility = WGPUShaderStage_Fragment;
        tex_entries[2].sampler.type = WGPUSamplerBindingType_Filtering;
        memset(&bgl_desc, 0, sizeof(bgl_desc));
        bgl_desc.entryCount = 3;
        bgl_desc.entries = tex_entries;
        tex_bgl = wgpuDeviceCreateBindGroupLayout(ctx->device, &bgl_desc);
        memset(&pl_desc, 0, sizeof(pl_desc));
        pl_desc.bindGroupLayoutCount = 1;
        pl_desc.bindGroupLayouts = &tex_bgl;
        pl = wgpuDeviceCreatePipelineLayout(ctx->device, &pl_desc);
        memset(&frag, 0, sizeof(frag));
        frag.entryPoint = wgpu_str("fs_main");
        frag.targetCount = 1;
        frag.targets = &color_target;
        memset(&rp_desc, 0, sizeof(rp_desc));
        rp_desc.layout = pl;
        rp_desc.vertex.entryPoint = wgpu_str("vs_main");
        rp_desc.primitive.topology = WGPUPrimitiveTopology_TriangleList;
        rp_desc.primitive.cullMode = WGPUCullMode_None;
        rp_desc.multisample.count = 1;
        rp_desc.multisample.mask = ~0u;
        rp_desc.fragment = &frag;
        ctx->blit_bgl = tex_bgl;
        ctx->kawase_bgl = wgpuDeviceCreateBindGroupLayout(ctx->device, &bgl_desc);
        if (!ctx->kawase_bgl) { wgpuPipelineLayoutRelease(pl); return -1; }

        {
            char *src = load_shader_override("blit.wgsl");
            mod = npl_ui_gpu_create_module(ctx->device, src ? src : NPL_UI_BLIT_WGSL,
                                     "npl_ui_blit_wgsl");
            free(src);
        }
        frag.module = mod;
        rp_desc.label = wgpu_str("npl_ui_blit_pipeline");
        rp_desc.vertex.module = mod;
        ctx->blit_pipeline = wgpuDeviceCreateRenderPipeline(ctx->device, &rp_desc);
        wgpuShaderModuleRelease(mod);
        if (!ctx->blit_pipeline) { wgpuPipelineLayoutRelease(pl); return -1; }

        wgpuPipelineLayoutRelease(pl);
        pl_desc.bindGroupLayouts = &ctx->kawase_bgl;
        pl = wgpuDeviceCreatePipelineLayout(ctx->device, &pl_desc);
        {
            char *src = load_shader_override("kawase.wgsl");
            mod = npl_ui_gpu_create_module(ctx->device, src ? src : NPL_UI_KAWASE_WGSL,
                                     "npl_ui_kawase_wgsl");
            free(src);
        }
        frag.module = mod;
        rp_desc.layout = pl;
        rp_desc.label = wgpu_str("npl_ui_kawase_pipeline");
        rp_desc.vertex.module = mod;
        ctx->kawase_pipeline = wgpuDeviceCreateRenderPipeline(ctx->device, &rp_desc);
        wgpuShaderModuleRelease(mod);
        wgpuPipelineLayoutRelease(pl);
        if (!ctx->kawase_pipeline) return -1;

        {
            WGPUBindGroupLayoutEntry glass_entries[4];
            WGPUShaderModule gmod;
            char *src = load_shader_override("glass.wgsl");
            gmod = npl_ui_gpu_create_module(ctx->device, src ? src : NPL_UI_GLASS_WGSL,
                                      "npl_ui_glass_wgsl");
            free(src);
            memset(glass_entries, 0, sizeof(glass_entries));
            glass_entries[0].binding = 0;
            glass_entries[0].visibility = WGPUShaderStage_Vertex | WGPUShaderStage_Fragment;
            glass_entries[0].buffer.type = WGPUBufferBindingType_Uniform;
            glass_entries[1].binding = 1;
            glass_entries[1].visibility = WGPUShaderStage_Vertex | WGPUShaderStage_Fragment;
            glass_entries[1].buffer.type = WGPUBufferBindingType_ReadOnlyStorage;
            glass_entries[2].binding = 2;
            glass_entries[2].visibility = WGPUShaderStage_Fragment;
            glass_entries[2].texture.sampleType = WGPUTextureSampleType_Float;
            glass_entries[2].texture.viewDimension = WGPUTextureViewDimension_2D;
            glass_entries[3].binding = 3;
            glass_entries[3].visibility = WGPUShaderStage_Fragment;
            glass_entries[3].sampler.type = WGPUSamplerBindingType_Filtering;
            memset(&bgl_desc, 0, sizeof(bgl_desc));
            bgl_desc.entryCount = 4;
            bgl_desc.entries = glass_entries;
            ctx->glass_bgl = wgpuDeviceCreateBindGroupLayout(ctx->device, &bgl_desc);
            if (!ctx->glass_bgl) { wgpuShaderModuleRelease(gmod); return -1; }
            memset(&pl_desc, 0, sizeof(pl_desc));
            pl_desc.bindGroupLayoutCount = 1;
            pl_desc.bindGroupLayouts = &ctx->glass_bgl;
            pl = wgpuDeviceCreatePipelineLayout(ctx->device, &pl_desc);
            frag.module = gmod;
            rp_desc.layout = pl;
            rp_desc.label = wgpu_str("npl_ui_glass_pipeline");
            rp_desc.vertex.module = gmod;
            ctx->glass_pipeline = wgpuDeviceCreateRenderPipeline(ctx->device, &rp_desc);
            wgpuShaderModuleRelease(gmod);
            wgpuPipelineLayoutRelease(pl);
            if (!ctx->glass_pipeline) return -1;
        }
    }

    memset(&samp_desc, 0, sizeof(samp_desc));
    samp_desc.addressModeV = WGPUAddressMode_ClampToEdge;
    samp_desc.addressModeW = WGPUAddressMode_ClampToEdge;
    samp_desc.magFilter = WGPUFilterMode_Linear;
    samp_desc.minFilter = WGPUFilterMode_Linear;
    samp_desc.mipmapFilter = WGPUMipmapFilterMode_Nearest;
    samp_desc.lodMaxClamp = 1.0f;
    samp_desc.maxAnisotropy = 1;
    ctx->atlas_sampler = wgpuDeviceCreateSampler(ctx->device, &samp_desc);

    if (npl_ui_gpu_ensure_atlas(ctx, 1, 1) != 0) return -1;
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

    if (npl_ui_gpu_material_init(ctx) != 0) return -1;
    return 0;
}
