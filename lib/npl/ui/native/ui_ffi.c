/*
 * ui_ffi.c — Thin C99 FFI entry points exposing L0 Native Shell & GPU Kernel
 * to Scheme ((npl ui native)).
 *
 * Strict L0 boundary rules:
 *   - No NPL heap pointers are stored in C; all resources use generation-tagged
 *     integer handles.
 *   - Blocking event waits are wrapped in npl_gc_block_begin() / end().
 *   - Caller-owned bytevectors carry DrawCmds, layout trees, events, and text.
 */

#include "npl.h"
#include "ui_internal.h"

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

static const NplBytevector *bv_const(NplVal v)
{
    if (!npl_is_ptr(v) || npl_header(v)->tag != BOX_BYTEVECTOR) return NULL;
    return (const NplBytevector *)npl_header(v);
}

static NplBytevector *bv_mut(NplVal v)
{
    if (!npl_is_ptr(v) || npl_header(v)->tag != BOX_BYTEVECTOR ||
        (npl_header(v)->flags & NPL_FLAG_LITERAL)) return NULL;
    return (NplBytevector *)npl_header(v);
}

static const NplString *str_const(NplVal v)
{
    if (!npl_is_ptr(v) || npl_header(v)->tag != BOX_STRING) return NULL;
    return (const NplString *)npl_header(v);
}

/* (ui-window-create title width height) -> handle (> 0) or -1 */
NplVal npl_ui_window_create(NplVal title_v, NplVal w_v, NplVal h_v)
{
    const NplString *title_s = str_const(title_v);
    int width, height;
    char *title_c = NULL;
    NplUiWindowSlot *slot = NULL;
    int64_t handle;
    NplUiNativeSurface surf;
    const NplUiGpuBackend *backend = npl_ui_gpu_wgpu_backend();

    if (!npl_is_fixnum(w_v) || !npl_is_fixnum(h_v)) return npl_fixnum(-1);
    width = (int)npl_fixnum_value(w_v);
    height = (int)npl_fixnum_value(h_v);
    if (width <= 0 || height <= 0) return npl_fixnum(-1);

    handle = npl_ui_slot_alloc(&slot);
    if (handle <= 0 || !slot) return npl_fixnum(-1);

    /* NPL strings may be narrow bytes or wide code points; use the runtime
     * conversion instead of assuming the internal buffer is UTF-8. */
    if (title_s) {
        title_c = npl_c_string_internal(title_s);
    }

    memset(&surf, 0, sizeof(surf));
    slot->platform = npl_ui_platform_create_window(
        title_c ? title_c : "NPL UI", width, height, &slot->eq, &surf);
    free(title_c);

    if (!slot->platform) {
        npl_ui_slot_release(slot);
        npl_ui_slot_close(handle);
        return npl_fixnum(-1);
    }

    npl_ui_platform_get_size(slot->platform, &slot->width, &slot->height, &slot->scale);
    slot->backend = backend;
    slot->gpu = backend->create_surface_ctx(
        &surf, (uint32_t)slot->width, (uint32_t)slot->height);
    if (!slot->gpu) {
        npl_ui_slot_release(slot);
        npl_ui_slot_close(handle);
        return npl_fixnum(-1);
    }

    npl_ui_slot_release(slot);
    return npl_fixnum(handle);
}

/* (ui-headless-create width height) -> handle (> 0) or -1 */
/* (ui-headless-set-scale handle scale) -> 0 or -1 */
NplVal npl_ui_headless_set_scale(NplVal h_v, NplVal scale_v)
{
    NplUiWindowSlot *slot;
    if (!npl_is_fixnum(h_v)) return npl_fixnum(-1);
    slot = npl_ui_slot_acquire(
        npl_ffi_to_int64(h_v, INT64_MIN, INT64_MAX, "int64_t",
                         "npl_ui_headless_set_scale"));
    if (!slot) return npl_fixnum(-1);
    slot->scale = (float)npl_real_double(scale_v);
    npl_ui_slot_release(slot);
    return npl_fixnum(0);
}

NplVal npl_ui_headless_create(NplVal w_v, NplVal h_v)
{
    int width, height;
    NplUiWindowSlot *slot = NULL;
    int64_t handle;
    const NplUiGpuBackend *backend = npl_ui_gpu_wgpu_backend();

    if (!npl_is_fixnum(w_v) || !npl_is_fixnum(h_v)) return npl_fixnum(-1);
    width = (int)npl_fixnum_value(w_v);
    height = (int)npl_fixnum_value(h_v);
    if (width <= 0 || height <= 0) return npl_fixnum(-1);

    handle = npl_ui_slot_alloc(&slot);
    if (handle <= 0 || !slot) return npl_fixnum(-1);

    slot->is_headless = 1;
    slot->width = width;
    slot->height = height;
    slot->scale = 1.0f;
    slot->backend = backend;
    slot->gpu = backend->create_headless_ctx((uint32_t)width, (uint32_t)height);
    if (!slot->gpu) {
        npl_ui_slot_release(slot);
        npl_ui_slot_close(handle);
        return npl_fixnum(-1);
    }

    npl_ui_slot_release(slot);
    return npl_fixnum(handle);
}

/* (ui-window-destroy handle) -> 0 or -1 */
NplVal npl_ui_window_destroy(NplVal h_v)
{
    if (!npl_is_fixnum(h_v)) return npl_fixnum(-1);
    return npl_fixnum(npl_ui_slot_close(npl_fixnum_value(h_v)));
}

/* (ui-window-info handle out-bv-16) -> 0 or -1
 * Writes [width:i32, height:i32, scale:f32, is_headless:i32]. */
NplVal npl_ui_window_info(NplVal h_v, NplVal out_v)
{
    NplUiWindowSlot *slot;
    NplBytevector *out = bv_mut(out_v);
    int32_t w, h, hl;
    float sc;

    if (!npl_is_fixnum(h_v) || !out || out->length < 16) return npl_fixnum(-1);
    slot = npl_ui_slot_acquire(npl_fixnum_value(h_v));
    if (!slot) return npl_fixnum(-1);

    if (slot->platform) {
        npl_ui_platform_get_size(slot->platform, &slot->width, &slot->height, &slot->scale);
    }
    w = slot->width;
    h = slot->height;
    sc = slot->scale;
    hl = slot->is_headless;
    npl_ui_slot_release(slot);

    memcpy(out->data + 0, &w, 4);
    memcpy(out->data + 4, &h, 4);
    memcpy(out->data + 8, &sc, 4);
    memcpy(out->data + 12, &hl, 4);
    return npl_fixnum(0);
}

/* (ui-window-poll handle timeout-ms events-bv text-bv) -> event count or -1 */
NplVal npl_ui_window_poll(NplVal h_v, NplVal timeout_v,
                          NplVal events_v, NplVal text_v)
{
    NplUiWindowSlot *slot;
    NplBytevector *ev_bv = bv_mut(events_v);
    NplBytevector *tx_bv = bv_mut(text_v);
    int timeout_ms;
    uint32_t max_ev, count, text_len = 0;

    if (!npl_is_fixnum(h_v) || !npl_is_fixnum(timeout_v) || !ev_bv) {
        return npl_fixnum(-1);
    }
    timeout_ms = (int)npl_fixnum_value(timeout_v);
    slot = npl_ui_slot_acquire(npl_fixnum_value(h_v));
    if (!slot) return npl_fixnum(-1);

    if (slot->platform) {
        if (timeout_ms == 0) {
            npl_ui_platform_poll_events(slot->platform);
        } else {
            npl_gc_block_begin();
            npl_ui_platform_wait_events(slot->platform, timeout_ms);
            npl_gc_block_end();
        }
    }

    max_ev = (uint32_t)(ev_bv->length / sizeof(NplUiEvent));
    count = npl_ui_eq_drain(
        &slot->eq,
        (NplUiEvent *)ev_bv->data, max_ev,
        tx_bv ? (char *)tx_bv->data : NULL,
        tx_bv ? (uint32_t)tx_bv->length : 0,
        &text_len);

    npl_ui_slot_release(slot);
    return npl_fixnum((int64_t)count);
}

/* (ui-window-wake handle) -> 0 or -1 */
NplVal npl_ui_window_wake(NplVal h_v)
{
    NplUiWindowSlot *slot;
    if (!npl_is_fixnum(h_v)) return npl_fixnum(-1);
    slot = npl_ui_slot_acquire(npl_fixnum_value(h_v));
    if (!slot) return npl_fixnum(-1);
    if (slot->platform) {
        npl_ui_platform_wake(slot->platform);
    }
    npl_ui_slot_release(slot);
    return npl_fixnum(0);
}

/* (ui-window-set-ime-rect handle x y w h) -> 0 or -1 */
NplVal npl_ui_window_set_ime_rect(NplVal h_v, NplVal x_v, NplVal y_v,
                                  NplVal w_v, NplVal h2_v)
{
    NplUiWindowSlot *slot;
    if (!npl_is_fixnum(h_v) || !npl_is_fixnum(x_v) || !npl_is_fixnum(y_v) ||
        !npl_is_fixnum(w_v) || !npl_is_fixnum(h2_v)) return npl_fixnum(-1);
    slot = npl_ui_slot_acquire(npl_fixnum_value(h_v));
    if (!slot) return npl_fixnum(-1);
    if (slot->platform) {
        npl_ui_platform_set_ime_rect(
            slot->platform,
            (int)npl_fixnum_value(x_v), (int)npl_fixnum_value(y_v),
            (int)npl_fixnum_value(w_v), (int)npl_fixnum_value(h2_v));
    }
    npl_ui_slot_release(slot);
    return npl_fixnum(0);
}

/* (ui-window-title handle out-bv) -> UTF-8 bytes written or -1 */
NplVal npl_ui_window_title(NplVal h_v, NplVal out_v)
{
    NplUiWindowSlot *slot;
    NplBytevector *out = bv_mut(out_v);
    int rc = -1;
    if (!npl_is_fixnum(h_v) || !out) return npl_fixnum(-1);
    slot = npl_ui_slot_acquire(npl_fixnum_value(h_v));
    if (!slot) return npl_fixnum(-1);
    if (slot->platform) {
        rc = npl_ui_platform_get_title(slot->platform, (char *)out->data,
                                       out->length);
    }
    npl_ui_slot_release(slot);
    return npl_fixnum(rc);
}

/* (ui-window-bind-scene handle root-id) -> 0 or -1 */
NplVal npl_ui_window_bind_scene(NplVal h_v, NplVal root_v)
{
    NplUiWindowSlot *slot;
    if (!npl_is_fixnum(h_v) || !npl_is_fixnum(root_v)) return npl_fixnum(-1);
    slot = npl_ui_slot_acquire(npl_fixnum_value(h_v));
    if (!slot) return npl_fixnum(-1);
    npl_ui_scene_bind_window(npl_fixnum_value(h_v),
                             (int32_t)npl_fixnum_value(root_v));
    if (slot->platform) {
        npl_ui_platform_set_live_resize_cb(
            slot->platform, npl_ui_scene_live_resize_cb, NULL);
    }
    npl_ui_slot_release(slot);
    return npl_fixnum(0);
}

/* (ui-window-unbind-scene handle) -> 0 or -1 */
NplVal npl_ui_window_unbind_scene(NplVal h_v)
{
    NplUiWindowSlot *slot;
    if (!npl_is_fixnum(h_v)) return npl_fixnum(-1);
    slot = npl_ui_slot_acquire(npl_fixnum_value(h_v));
    if (!slot) return npl_fixnum(-1);
    if (slot->platform) {
        npl_ui_platform_set_live_resize_cb(slot->platform, NULL, NULL);
    }
    npl_ui_scene_bind_window(0, 0);
    npl_ui_slot_release(slot);
    return npl_fixnum(0);
}

/* (ui-scene-simulate-resize phys-w phys-h scale) -> 0
 * Acceptance hook: drives the same callback the platform live-resize path
 * uses, so a headless test can assert resize + repaint synchronously. */
NplVal npl_ui_scene_simulate_resize(NplVal w_v, NplVal h_v, NplVal scale_v)
{
    if (!npl_is_fixnum(w_v) || !npl_is_fixnum(h_v)) return npl_fixnum(-1);
    npl_ui_scene_live_resize_cb(NULL, (int)npl_fixnum_value(w_v),
                                (int)npl_fixnum_value(h_v),
                                (float)npl_real_double(scale_v));
    return npl_fixnum(0);
}

/* (ui-window-set-cursor handle cursor-id) -> 0 or -1 */
NplVal npl_ui_window_set_cursor_ffi(NplVal h_v, NplVal cursor_v)
{
    NplUiWindowSlot *slot;
    int cursor;
    if (!npl_is_fixnum(h_v) || !npl_is_fixnum(cursor_v)) return npl_fixnum(-1);
    cursor = (int)npl_fixnum_value(cursor_v);
    slot = npl_ui_slot_acquire(npl_fixnum_value(h_v));
    if (!slot) return npl_fixnum(-1);
    if (!slot->platform) {
        npl_ui_slot_release(slot);
        return npl_fixnum(-1);
    }
    npl_ui_platform_set_cursor(slot->platform, cursor);
    npl_ui_slot_release(slot);
    return npl_fixnum(0);
}

/* (ui-window-set-appearance handle mode) -> 0 or -1
 * mode: 0 = system, 1 = dark, 2 = light */
NplVal npl_ui_window_set_appearance(NplVal h_v, NplVal mode_v)
{
    NplUiWindowSlot *slot;
    if (!npl_is_fixnum(h_v) || !npl_is_fixnum(mode_v)) return npl_fixnum(-1);
    slot = npl_ui_slot_acquire(npl_fixnum_value(h_v));
    if (!slot) return npl_fixnum(-1);
    if (slot->platform) {
        npl_ui_platform_set_appearance(slot->platform,
                                       (int)npl_fixnum_value(mode_v));
    }
    npl_ui_slot_release(slot);
    return npl_fixnum(0);
}

/* (ui-frame-submit handle cmd-bv cmd-len) -> 0 or -1 */
NplVal npl_ui_frame_submit(NplVal h_v, NplVal cmd_v, NplVal len_v)
{
    NplUiWindowSlot *slot;
    const NplBytevector *cmd = bv_const(cmd_v);
    size_t len;
    int rc;

    if (!npl_is_fixnum(h_v) || !cmd) return npl_fixnum(-1);
    len = (size_t)npl_ffi_to_uint64(len_v, (uint64_t)cmd->length, "size_t",
                                    "npl_ui_frame_submit");
    if (len > cmd->length) return npl_fixnum(-1);

    slot = npl_ui_slot_acquire(npl_fixnum_value(h_v));
    if (!slot) return npl_fixnum(-1);

    if (slot->platform) {
        int nw = slot->width, nh = slot->height;
        float ns = slot->scale;
        npl_ui_platform_get_size(slot->platform, &nw, &nh, &ns);
        if (nw > 0 && nh > 0 && (nw != slot->width || nh != slot->height)) {
            slot->width = nw;
            slot->height = nh;
            slot->scale = ns;
            slot->backend->resize(slot->gpu, (uint32_t)nw, (uint32_t)nh);
        }
    }

    npl_ui_text_sync_atlas(slot->gpu, slot->backend);
    rc = slot->backend->submit_frame(
        slot->gpu, cmd->data, len,
        (float)slot->width / (slot->scale > 0.0f ? slot->scale : 1.0f),
        (float)slot->height / (slot->scale > 0.0f ? slot->scale : 1.0f),
        slot->scale);
    npl_ui_text_frame_end();

    npl_ui_slot_release(slot);
    return npl_fixnum(rc);
}

/* (ui-headless-readback handle out-rgba-bv) -> bytes written or -1 */
NplVal npl_ui_headless_readback(NplVal h_v, NplVal out_v)
{
    NplUiWindowSlot *slot;
    NplBytevector *out = bv_mut(out_v);
    int rc;

    if (!npl_is_fixnum(h_v) || !out) return npl_fixnum(-1);
    slot = npl_ui_slot_acquire(npl_fixnum_value(h_v));
    if (!slot) return npl_fixnum(-1);

    rc = slot->backend->readback_rgba(slot->gpu, out->data, out->length);
    npl_ui_slot_release(slot);
    return npl_fixnum(rc);
}

/* (ui-clipboard-get handle out-bv) -> bytes written or -1 */
NplVal npl_ui_clipboard_get(NplVal h_v, NplVal out_v)
{
    NplUiWindowSlot *slot;
    NplBytevector *out = bv_mut(out_v);
    int rc = 0;

    if (!npl_is_fixnum(h_v) || !out) return npl_fixnum(-1);
    slot = npl_ui_slot_acquire(npl_fixnum_value(h_v));
    if (!slot) return npl_fixnum(-1);

    if (slot->platform) {
        rc = npl_ui_platform_clipboard_get(slot->platform, (char *)out->data, out->length);
    }
    npl_ui_slot_release(slot);
    return npl_fixnum(rc);
}

/* (ui-clipboard-set handle text-bv) -> 0 or -1 */
NplVal npl_ui_clipboard_set(NplVal h_v, NplVal text_v)
{
    NplUiWindowSlot *slot;
    const NplBytevector *tx = bv_const(text_v);
    int rc = 0;

    if (!npl_is_fixnum(h_v) || !tx) return npl_fixnum(-1);
    slot = npl_ui_slot_acquire(npl_fixnum_value(h_v));
    if (!slot) return npl_fixnum(-1);

    if (slot->platform) {
        rc = npl_ui_platform_clipboard_set(slot->platform, (const char *)tx->data, tx->length);
    }
    npl_ui_slot_release(slot);
    return npl_fixnum(rc);
}

/* (ui-layout-compute nodes-bv node-count root-w root-h out-rects-bv) -> count or -1 */
NplVal npl_ui_layout_compute(NplVal nodes_v, NplVal count_v,
                             NplVal rw_v, NplVal rh_v, NplVal out_v)
{
    const NplBytevector *nodes = bv_const(nodes_v);
    NplBytevector *out = bv_mut(out_v);
    int64_t count;
    float rw, rh;

    if (!nodes || !out || !npl_is_fixnum(count_v)) return npl_fixnum(-1);
    count = npl_fixnum_value(count_v);
    if (count < 0 || (size_t)count * 100 > nodes->length) return npl_fixnum(-1);
    rw = (float)npl_real_double(rw_v);
    rh = (float)npl_real_double(rh_v);

    return npl_fixnum(npl_ui_layout_solve(
        nodes->data, (size_t)count * 100, rw, rh, out->data, out->length));
}

/* (ui-scene-node-create id kind) -> 0 or -1 */
NplVal npl_ui_scene_node_create_ffi(NplVal id_v, NplVal kind_v)
{
    if (!npl_is_fixnum(id_v) || !npl_is_fixnum(kind_v)) return npl_fixnum(-1);
    return npl_fixnum(npl_ui_scene_node_create(
        (int32_t)npl_fixnum_value(id_v), (int32_t)npl_fixnum_value(kind_v)));
}

/* (ui-scene-node-set-layout id spec-bv) -> 0 or -1 */
NplVal npl_ui_scene_node_set_layout_ffi(NplVal id_v, NplVal spec_v)
{
    const NplBytevector *spec = bv_const(spec_v);
    if (!npl_is_fixnum(id_v) || !spec) return npl_fixnum(-1);
    return npl_fixnum(npl_ui_scene_node_set_layout(
        (int32_t)npl_fixnum_value(id_v), spec->data, spec->length));
}

/* (ui-scene-node-set-meta id kind clip scroll-x scroll-y) -> 0 or -1 */
NplVal npl_ui_scene_node_set_meta_ffi(NplVal id_v, NplVal kind_v, NplVal clip_v,
                                  NplVal sx_v, NplVal sy_v)
{
    if (!npl_is_fixnum(id_v) || !npl_is_fixnum(kind_v) ||
        !npl_is_fixnum(clip_v)) return npl_fixnum(-1);
    return npl_fixnum(npl_ui_scene_node_set_meta(
        (int32_t)npl_fixnum_value(id_v), (int32_t)npl_fixnum_value(kind_v),
        (int32_t)npl_fixnum_value(clip_v),
        (float)npl_real_double(sx_v), (float)npl_real_double(sy_v)));
}

/* (ui-text-missing-glyphs text-bv family) -> count */
NplVal npl_ui_text_missing_glyphs_ffi(NplVal text_v, NplVal family_v)
{
    const NplBytevector *text = bv_const(text_v);
    if (!text || !npl_is_fixnum(family_v)) return npl_fixnum(-1);
    return npl_fixnum(npl_ui_text_missing_glyphs(
        (const char *)text->data, text->length,
        (int)npl_fixnum_value(family_v)));
}

/* (ui-scene-animate-spring-vel id ch pos vel target k d) -> 0 or -1 */
NplVal npl_ui_scene_animate_spring_vel_ffi(NplVal id_v, NplVal ch_v,
                                           NplVal pos_v, NplVal vel_v,
                                           NplVal target_v, NplVal k_v,
                                           NplVal d_v)
{
    int64_t id, ch;
    if (!npl_is_fixnum(id_v) || !npl_is_fixnum(ch_v)) return npl_fixnum(-1);
    id = npl_ffi_to_int64(id_v, INT32_MIN, INT32_MAX, "int32_t",
                          "npl_ui_scene_animate_spring_vel");
    ch = npl_ffi_to_int64(ch_v, INT32_MIN, INT32_MAX, "int32_t",
                          "npl_ui_scene_animate_spring_vel");
    return npl_fixnum(npl_ui_scene_animate_spring_vel(
        (int32_t)id, (int32_t)ch,
        (float)npl_real_double(pos_v), (float)npl_real_double(vel_v),
        (float)npl_real_double(target_v),
        (float)npl_real_double(k_v), (float)npl_real_double(d_v)));
}

/* (ui-image-create w h rgba-bv) -> image id or -1.  Pixels are packed RGBA8. */
NplVal npl_ui_image_create_ffi(NplVal w_v, NplVal h_v, NplVal rgba_v)
{
    const NplBytevector *rgba = bv_const(rgba_v);
    int64_t w, h;
    if (!npl_is_fixnum(w_v) || !npl_is_fixnum(h_v) || !rgba) return npl_fixnum(-1);
    w = npl_ffi_to_int64(w_v, 1, UINT32_MAX, "int64_t",
                         "npl_ui_image_create");
    h = npl_ffi_to_int64(h_v, 1, UINT32_MAX, "int64_t",
                         "npl_ui_image_create");
    return npl_fixnum(npl_ui_image_create(
        (uint32_t)w, (uint32_t)h, rgba->data, rgba->length));
}

/* (ui-image-destroy image-id) -> 0 or -1 */
NplVal npl_ui_image_destroy_ffi(NplVal id_v)
{
    if (!npl_is_fixnum(id_v)) return npl_fixnum(-1);
    return npl_fixnum(npl_ui_image_destroy((int32_t)npl_fixnum_value(id_v)));
}

/* (ui-scene-node-set-transform id tx ty sx sy opacity) -> 0 or -1 */
NplVal npl_ui_scene_node_set_transform_ffi(NplVal id_v, NplVal tx_v,
                                           NplVal ty_v, NplVal sx_v,
                                           NplVal sy_v, NplVal op_v)
{
    if (!npl_is_fixnum(id_v)) return npl_fixnum(-1);
    return npl_fixnum(npl_ui_scene_node_set_transform(
        (int32_t)npl_fixnum_value(id_v),
        (float)npl_real_double(tx_v), (float)npl_real_double(ty_v),
        (float)npl_real_double(sx_v), (float)npl_real_double(sy_v),
        (float)npl_real_double(op_v)));
}

/* (ui-scene-node-set-style id style-bv) -> 0 or -1 */
NplVal npl_ui_scene_node_set_style_ffi(NplVal id_v, NplVal style_v)
{
    const NplBytevector *style = bv_const(style_v);
    if (!npl_is_fixnum(id_v) || !style) return npl_fixnum(-1);
    return npl_fixnum(npl_ui_scene_node_set_style(
        (int32_t)npl_fixnum_value(id_v), style->data, style->length));
}

/* (ui-scene-node-set-text id text-bv) -> 0 or -1 */
NplVal npl_ui_scene_node_set_text_ffi(NplVal id_v, NplVal text_v)
{
    const NplBytevector *text = bv_const(text_v);
    if (!npl_is_fixnum(id_v) || !text) return npl_fixnum(-1);
    return npl_fixnum(npl_ui_scene_node_set_text(
        (int32_t)npl_fixnum_value(id_v), (const char *)text->data,
        text->length));
}

/* (ui-scene-node-set-custom-draw id draw-bv) -> 0 or -1 */
NplVal npl_ui_scene_node_set_custom_draw_ffi(NplVal id_v, NplVal draw_v)
{
    const NplBytevector *draw = bv_const(draw_v);
    if (!npl_is_fixnum(id_v) || !draw) return npl_fixnum(-1);
    return npl_fixnum(npl_ui_scene_node_set_custom_draw(
        (int32_t)npl_fixnum_value(id_v), draw->data, draw->length));
}

/* (ui-scene-paint root r g b scale out-bv) -> bytes written or -1 */
NplVal npl_ui_scene_paint_ffi(NplVal root_v, NplVal r_v, NplVal g_v, NplVal b_v,
                          NplVal scale_v, NplVal out_v)
{
    NplBytevector *out = bv_mut(out_v);
    if (!npl_is_fixnum(root_v) || !out) return npl_fixnum(-1);
    return npl_fixnum(npl_ui_scene_paint(
        (int32_t)npl_fixnum_value(root_v),
        (float)npl_real_double(r_v), (float)npl_real_double(g_v),
        (float)npl_real_double(b_v), (float)npl_real_double(scale_v),
        out->data, out->length));
}

/* (ui-scene-node-add-child parent child) -> 0 or -1 */
NplVal npl_ui_scene_node_add_child_ffi(NplVal p_v, NplVal c_v)
{
    if (!npl_is_fixnum(p_v) || !npl_is_fixnum(c_v)) return npl_fixnum(-1);
    return npl_fixnum(npl_ui_scene_node_add_child(
        (int32_t)npl_fixnum_value(p_v), (int32_t)npl_fixnum_value(c_v)));
}

/* (ui-scene-node-remove-child parent child) -> 0 or -1 */
NplVal npl_ui_scene_node_remove_child_ffi(NplVal p_v, NplVal c_v)
{
    if (!npl_is_fixnum(p_v) || !npl_is_fixnum(c_v)) return npl_fixnum(-1);
    return npl_fixnum(npl_ui_scene_node_remove_child(
        (int32_t)npl_fixnum_value(p_v), (int32_t)npl_fixnum_value(c_v)));
}

/* (ui-scene-node-set-children parent children-i32-bv) -> 0 or -1 */
NplVal npl_ui_scene_node_set_children_ffi(NplVal p_v, NplVal children_v)
{
    const NplBytevector *children = bv_const(children_v);
    if (!npl_is_fixnum(p_v) || !children ||
        children->length % 4 != 0) return npl_fixnum(-1);
    return npl_fixnum(npl_ui_scene_node_set_children(
        (int32_t)npl_fixnum_value(p_v),
        (const int32_t *)children->data, (int32_t)(children->length / 4)));
}

/* (ui-scene-node-destroy id) -> 0 */
NplVal npl_ui_scene_node_destroy_ffi(NplVal id_v)
{
    if (npl_is_fixnum(id_v)) {
        npl_ui_scene_node_destroy((int32_t)npl_fixnum_value(id_v));
    }
    return npl_fixnum(0);
}

/* (ui-scene-layout root w h handles-i32-bv rects-bv transforms-bv) -> count or -1 */
NplVal npl_ui_scene_layout_ffi(NplVal root_v, NplVal w_v, NplVal h_v,
                           NplVal handles_v, NplVal rects_v, NplVal xf_v)
{
    const NplBytevector *handles = bv_const(handles_v);
    NplBytevector *rects = bv_mut(rects_v);
    NplBytevector *xf = bv_mut(xf_v);
    if (!npl_is_fixnum(root_v) || !handles || !rects || !xf ||
        handles->length % 4 != 0) return npl_fixnum(-1);
    return npl_fixnum(npl_ui_scene_layout(
        (int32_t)npl_fixnum_value(root_v),
        (float)npl_real_double(w_v), (float)npl_real_double(h_v),
        (const int32_t *)handles->data, (int32_t)(handles->length / 4),
        rects->data, rects->length, xf->data, xf->length));
}

/* (ui-scene-hit-test root x y) -> node id or 0 */
NplVal npl_ui_scene_hit_test_ffi(NplVal root_v, NplVal x_v, NplVal y_v)
{
    if (!npl_is_fixnum(root_v)) return npl_fixnum(0);
    return npl_fixnum(npl_ui_scene_hit_test(
        (int32_t)npl_fixnum_value(root_v),
        (float)npl_real_double(x_v), (float)npl_real_double(y_v)));
}

/* (ui-scene-animate-spring id channel target stiffness damping) -> 0 or -1 */
NplVal npl_ui_scene_animate_spring_ffi(NplVal id_v, NplVal ch_v, NplVal target_v,
                                   NplVal k_v, NplVal d_v)
{
    if (!npl_is_fixnum(id_v) || !npl_is_fixnum(ch_v)) return npl_fixnum(-1);
    return npl_fixnum(npl_ui_scene_animate_spring(
        (int32_t)npl_fixnum_value(id_v), (int32_t)npl_fixnum_value(ch_v),
        (float)npl_real_double(target_v), (float)npl_real_double(k_v),
        (float)npl_real_double(d_v)));
}

/* (ui-scene-oscillate id channel base amp freq phase) -> 0/-1
 * (ui-scene-oscillate-stop id channel) -> 0/-1 */
NplVal npl_ui_scene_oscillate_ffi(NplVal id_v, NplVal ch_v, NplVal base_v,
                                 NplVal amp_v, NplVal freq_v, NplVal phase_v)
{
    if (!npl_is_fixnum(id_v) || !npl_is_fixnum(ch_v)) return npl_fixnum(-1);
    return npl_fixnum(npl_ui_scene_oscillate(
        (int32_t)npl_fixnum_value(id_v), (int32_t)npl_fixnum_value(ch_v),
        (float)npl_real_double(base_v), (float)npl_real_double(amp_v),
        (float)npl_real_double(freq_v), (float)npl_real_double(phase_v)));
}

NplVal npl_ui_scene_oscillate_stop_ffi(NplVal id_v, NplVal ch_v)
{
    if (!npl_is_fixnum(id_v) || !npl_is_fixnum(ch_v)) return npl_fixnum(-1);
    return npl_fixnum(npl_ui_scene_oscillate_stop(
        (int32_t)npl_fixnum_value(id_v), (int32_t)npl_fixnum_value(ch_v)));
}

/* (ui-scene-set-corner-style corner) -> 0 */
NplVal npl_ui_scene_set_corner_style_ffi(NplVal corner_v)
{
    if (!npl_is_fixnum(corner_v)) return npl_fixnum(-1);
    npl_ui_scene_set_corner_style((int32_t)npl_fixnum_value(corner_v));
    return npl_fixnum(0);
}

/* (ui-scene-tick dt) -> active animation count */
NplVal npl_ui_scene_tick_ffi(NplVal dt_v){
    return npl_fixnum(npl_ui_scene_tick((float)npl_real_double(dt_v)));
}

/* (ui-scene-active-anims) -> count */
NplVal npl_ui_scene_active_anims_ffi(NplVal unused)
{
    (void)unused;
    return npl_fixnum(npl_ui_scene_active_anims());
}

/* (ui-scene-text-measure-count) -> count */
NplVal npl_ui_scene_text_measure_count(NplVal unused)
{
    (void)unused;
    return npl_fixnum(npl_ui_text_measure_count());
}

/* (ui-text-measure utf8-bv font-size weight max-width scale family out-16-bv)
 * -> 0 or -1 */
NplVal npl_ui_text_measure(NplVal utf8_v, NplVal size_v, NplVal weight_v,
                           NplVal maxw_v, NplVal scale_v, NplVal family_v,
                           NplVal out_v)
{
    const NplBytevector *utf8 = bv_const(utf8_v);
    NplBytevector *out = bv_mut(out_v);
    NplUiTextMetrics m;

    if (!utf8 || !out || out->length < 16 || !npl_is_fixnum(weight_v) ||
        !npl_is_fixnum(family_v)) {
        return npl_fixnum(-1);
    }
    if (npl_ui_text_measure_utf8(
            (const char *)utf8->data, utf8->length,
            (float)npl_real_double(size_v),
            (int)npl_fixnum_value(weight_v),
            (float)npl_real_double(maxw_v),
            (float)npl_real_double(scale_v),
            (int)npl_fixnum_value(family_v), &m) != 0) {
        return npl_fixnum(-1);
    }
    memcpy(out->data + 0, &m.width, 4);
    memcpy(out->data + 4, &m.height, 4);
    memcpy(out->data + 8, &m.ascent, 4);
    memcpy(out->data + 12, &m.descent, 4);
    return npl_fixnum(0);
}

/* (ui-text-shape utf8-bv font-size weight max-width scale wrap-mode family
 * out-glyphs-bv) -> glyph count or -1 */
NplVal npl_ui_text_shape(NplVal utf8_v, NplVal size_v, NplVal weight_v,
                         NplVal maxw_v, NplVal scale_v, NplVal wrap_v,
                         NplVal family_v, NplVal out_v)
{
    const NplBytevector *utf8 = bv_const(utf8_v);
    NplBytevector *out = bv_mut(out_v);
    uint32_t count = 0;

    if (!utf8 || !out || !npl_is_fixnum(weight_v) || !npl_is_fixnum(wrap_v) ||
        !npl_is_fixnum(family_v)) {
        return npl_fixnum(-1);
    }
    if (npl_ui_text_shape_utf8(
            (const char *)utf8->data, utf8->length,
            (float)npl_real_double(size_v),
            (int)npl_fixnum_value(weight_v),
            (float)npl_real_double(maxw_v),
            (float)npl_real_double(scale_v),
            (int)npl_fixnum_value(wrap_v),
            (int)npl_fixnum_value(family_v),
            out->data, out->length, &count) < 0) {
        return npl_fixnum(-1);
    }
    return npl_fixnum((int64_t)count);
}

/* (ui-path-tessellate cmds-bv color-rgba stroke-width fill-flag out-vertices-bv)
 * -> vertex count or -1.  Output vertices are 16-byte NplUiPathVertex values. */
NplVal npl_ui_path_tessellate(NplVal cmds_v, NplVal color_v, NplVal width_v,
                              NplVal fill_v, NplVal out_v)
{
    const NplBytevector *cmds = bv_const(cmds_v);
    NplBytevector *out = bv_mut(out_v);
    uint32_t count = 0;
    uint32_t color;
    int fill;

    if (!cmds || !out || !npl_is_fixnum(color_v) || !npl_is_fixnum(fill_v)) {
        return npl_fixnum(-1);
    }
    color = (uint32_t)npl_fixnum_value(color_v);
    fill = npl_fixnum_value(fill_v) != 0;
    if (npl_ui_path_build(cmds->data, cmds->length, color,
                          (float)npl_real_double(width_v), fill,
                          out->data, out->length, &count) != 0) {
        return npl_fixnum(-1);
    }
    return npl_fixnum((int64_t)count);
}

/* (ui-shader-compile source) -> material id or diagnostic string */
NplVal npl_ui_shader_compile(NplVal src_v)
{
    const NplString *src = str_const(src_v);
    char *utf8;
    char diag[2048];
    uint32_t id;
    if (!src) {
        return npl_string("shader source must be a string",
                          (uint32_t)strlen("shader source must be a string"));
    }
    utf8 = npl_c_string_internal(src);
    if (!utf8) return npl_string("out of memory", 13);
    diag[0] = '\0';
    id = npl_ui_material_compile(utf8, (uint32_t)strlen(utf8), diag,
                                 sizeof(diag));
    free(utf8);
    if (id != 0) return npl_fixnum((int64_t)id);
    return npl_string(diag, (uint32_t)strlen(diag));
}

/* (ui-shader-reload! id source) -> 0 or diagnostic string */
NplVal npl_ui_shader_reload(NplVal id_v, NplVal src_v)
{
    const NplString *src = str_const(src_v);
    char *utf8;
    char diag[2048];
    int rc;
    if (!npl_is_fixnum(id_v) || !src) {
        return npl_string("reload needs a material id and a string",
                          (uint32_t)strlen("reload needs a material id and a string"));
    }
    utf8 = npl_c_string_internal(src);
    if (!utf8) return npl_string("out of memory", 13);
    diag[0] = '\0';
    rc = npl_ui_material_reload((uint32_t)npl_fixnum_value(id_v), utf8,
                                (uint32_t)strlen(utf8), diag, sizeof(diag));
    free(utf8);
    if (rc == 0) return npl_fixnum(0);
    return npl_string(diag, (uint32_t)strlen(diag));
}

/* (ui-shader-destroy! id) -> 0 or -1 */
NplVal npl_ui_shader_destroy(NplVal id_v)
{
    if (!npl_is_fixnum(id_v)) return npl_fixnum(-1);
    return npl_fixnum(npl_ui_material_destroy(
        (uint32_t)npl_fixnum_value(id_v)));
}

/* (ui-icon-emit icon-id x y w h color-rgba stroke out-vertices-bv)
 * -> vertex count or -1.  Vertices are 16-byte NplUiPathVertex values. */
NplVal npl_ui_icon_emit(NplVal id_v, NplVal x_v, NplVal y_v, NplVal w_v,
                        NplVal h_v, NplVal color_v, NplVal stroke_v,
                        NplVal out_v)
{
    NplBytevector *out = bv_mut(out_v);
    uint32_t count = 0;

    if (!out || !npl_is_fixnum(id_v) || !npl_is_fixnum(color_v)) {
        return npl_fixnum(-1);
    }
    if (npl_ui_icon_build((int32_t)npl_fixnum_value(id_v),
                          (float)npl_real_double(x_v),
                          (float)npl_real_double(y_v),
                          (float)npl_real_double(w_v),
                          (float)npl_real_double(h_v),
                          (uint32_t)npl_fixnum_value(color_v),
                          (float)npl_real_double(stroke_v),
                          out->data, out->length, &count) != 0) {
        return npl_fixnum(-1);
    }
    return npl_fixnum((int64_t)count);
}

/* (ui-text-begin-frame) -> 0 */
NplVal npl_ui_text_begin_frame(NplVal unused)
{
    (void)unused;
    npl_ui_text_frame_begin();
    return npl_fixnum(0);
}

/* (ui-text-end-frame) -> 0 */
NplVal npl_ui_text_end_frame(NplVal unused)
{
    (void)unused;
    npl_ui_text_frame_end();
    return npl_fixnum(0);
}

/* (ui-f32-bits x) -> uint32 bits as a non-negative fixnum */
NplVal npl_ui_f32_bits(NplVal x_v)
{
    float f = (float)npl_real_double(x_v);
    uint32_t bits;
    memcpy(&bits, &f, sizeof(bits));
    return npl_fixnum((int64_t)bits);
}

/* (ui-bits-f32 u) -> flonum */
NplVal npl_ui_bits_f32(NplVal u_v)
{
    uint64_t u;
    uint32_t bits;
    float f;
    u = npl_ffi_to_uint64(u_v, 0xFFFFFFFFu, "uint32_t", "npl_ui_bits_f32");
    bits = (uint32_t)u;
    memcpy(&f, &bits, sizeof(f));
    return npl_float((double)f);
}
