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

/* (ui-text-measure utf8-bv font-size weight max-width scale out-16-bv) -> 0 or -1 */
NplVal npl_ui_text_measure(NplVal utf8_v, NplVal size_v, NplVal weight_v,
                           NplVal maxw_v, NplVal scale_v, NplVal out_v)
{
    const NplBytevector *utf8 = bv_const(utf8_v);
    NplBytevector *out = bv_mut(out_v);
    NplUiTextMetrics m;

    if (!utf8 || !out || out->length < 16 || !npl_is_fixnum(weight_v)) {
        return npl_fixnum(-1);
    }
    if (npl_ui_text_measure_utf8(
            (const char *)utf8->data, utf8->length,
            (float)npl_real_double(size_v),
            (int)npl_fixnum_value(weight_v),
            (float)npl_real_double(maxw_v),
            (float)npl_real_double(scale_v), &m) != 0) {
        return npl_fixnum(-1);
    }
    memcpy(out->data + 0, &m.width, 4);
    memcpy(out->data + 4, &m.height, 4);
    memcpy(out->data + 8, &m.ascent, 4);
    memcpy(out->data + 12, &m.descent, 4);
    return npl_fixnum(0);
}

/* (ui-text-shape utf8-bv font-size weight max-width scale wrap-mode out-glyphs-bv)
 * -> glyph count or -1 */
NplVal npl_ui_text_shape(NplVal utf8_v, NplVal size_v, NplVal weight_v,
                         NplVal maxw_v, NplVal scale_v, NplVal wrap_v,
                         NplVal out_v)
{
    const NplBytevector *utf8 = bv_const(utf8_v);
    NplBytevector *out = bv_mut(out_v);
    uint32_t count = 0;

    if (!utf8 || !out || !npl_is_fixnum(weight_v) || !npl_is_fixnum(wrap_v)) {
        return npl_fixnum(-1);
    }
    if (npl_ui_text_shape_utf8(
            (const char *)utf8->data, utf8->length,
            (float)npl_real_double(size_v),
            (int)npl_fixnum_value(weight_v),
            (float)npl_real_double(maxw_v),
            (float)npl_real_double(scale_v),
            (int)npl_fixnum_value(wrap_v),
            out->data, out->length, &count) < 0) {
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
