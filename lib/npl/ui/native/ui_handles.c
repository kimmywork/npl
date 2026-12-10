/*
 * ui_handles.c — Generation-tagged window/surface handle lease table and
 * thread-safe event ring buffer.
 *
 * Follows the same gen + idx + active_ops lease discipline as runtime/net.c
 * so Scheme never holds raw native pointers and destroying a window while
 * another thread wakes it cannot cause use-after-free.
 */

#include "ui_internal.h"

#include <pthread.h>
#include <stdlib.h>
#include <string.h>

static pthread_mutex_t g_ui_lock = PTHREAD_MUTEX_INITIALIZER;
static NplUiWindowSlot *g_slots[NPL_UI_MAX_WINDOWS];
static uint64_t g_next_gen = 1;

int npl_ui_eq_init(NplUiEventQueue *q)
{
    pthread_mutex_t *mtx;
    memset(q, 0, sizeof(*q));
    mtx = (pthread_mutex_t *)malloc(sizeof(pthread_mutex_t));
    if (!mtx) return -1;
    if (pthread_mutex_init(mtx, NULL) != 0) {
        free(mtx);
        return -1;
    }
    q->lock = mtx;
    return 0;
}

void npl_ui_eq_destroy(NplUiEventQueue *q)
{
    if (!q || !q->lock) return;
    pthread_mutex_destroy((pthread_mutex_t *)q->lock);
    free(q->lock);
    q->lock = NULL;
}

void npl_ui_eq_push(NplUiEventQueue *q, const NplUiEvent *ev,
                    const char *utf8_text, uint32_t text_len)
{
    pthread_mutex_t *mtx;
    NplUiEvent copy;

    if (!q || !q->lock || !ev) return;
    mtx = (pthread_mutex_t *)q->lock;
    pthread_mutex_lock(mtx);

    /* Coalesce consecutive mouse moves and wheel deltas: one frame should see
     * the net motion/scroll, not a burst of intermediate events. */
    if (q->count > 0) {
        uint32_t last_idx = (q->tail + NPL_UI_EVENT_QUEUE_CAP - 1) % NPL_UI_EVENT_QUEUE_CAP;
        NplUiEvent *last = &q->events[last_idx];
        if (ev->type == NPL_UI_EVT_MOUSE_MOVE &&
            last->type == NPL_UI_EVT_MOUSE_MOVE) {
            last->type = ev->type;
            last->mods = ev->mods;
            last->a = ev->a;
            last->b = ev->b;
            last->f0 = ev->f0;
            last->f1 = ev->f1;
            pthread_mutex_unlock(mtx);
            return;
        }
        if (ev->type == NPL_UI_EVT_MOUSE_WHEEL &&
            last->type == NPL_UI_EVT_MOUSE_WHEEL) {
            last->f0 += ev->f0;
            last->f1 += ev->f1;
            last->mods = ev->mods;
            last->b = ev->b;
            pthread_mutex_unlock(mtx);
            return;
        }
    }

    if (q->count >= NPL_UI_EVENT_QUEUE_CAP) {
        /* Drop oldest event when full; never block OS callback threads. */
        q->head = (q->head + 1) % NPL_UI_EVENT_QUEUE_CAP;
        q->count--;
    }

    copy = *ev;
    copy.text_offset = 0;
    copy.text_len = 0;

    if (utf8_text && text_len > 0 && text_len < NPL_UI_TEXT_RING_CAP) {
        if (q->text_head + text_len > NPL_UI_TEXT_RING_CAP) {
            q->text_head = 0;
        }
        memcpy(q->text_buf + q->text_head, utf8_text, text_len);
        copy.text_offset = q->text_head;
        copy.text_len = text_len;
        q->text_head += text_len;
    }

    q->events[q->tail] = copy;
    q->tail = (q->tail + 1) % NPL_UI_EVENT_QUEUE_CAP;
    q->count++;

    pthread_mutex_unlock(mtx);
}

uint32_t npl_ui_eq_drain(NplUiEventQueue *q, NplUiEvent *out_events,
                         uint32_t max_events, char *out_text,
                         uint32_t max_text, uint32_t *out_text_len)
{
    pthread_mutex_t *mtx;
    uint32_t n = 0;
    uint32_t text_pos = 0;

    if (out_text_len) *out_text_len = 0;
    if (!q || !q->lock || !out_events || max_events == 0) return 0;

    mtx = (pthread_mutex_t *)q->lock;
    pthread_mutex_lock(mtx);

    while (q->count > 0 && n < max_events) {
        NplUiEvent ev = q->events[q->head];
        q->head = (q->head + 1) % NPL_UI_EVENT_QUEUE_CAP;
        q->count--;

        if (ev.text_len > 0 && out_text && text_pos + ev.text_len <= max_text) {
            memcpy(out_text + text_pos, q->text_buf + ev.text_offset, ev.text_len);
            ev.text_offset = text_pos;
            text_pos += ev.text_len;
        } else {
            ev.text_offset = 0;
            ev.text_len = 0;
        }

        out_events[n++] = ev;
    }

    if (q->count == 0) {
        q->text_head = 0;
    }

    pthread_mutex_unlock(mtx);

    if (out_text_len) *out_text_len = text_pos;
    return n;
}

static void slot_finalize_unlocked(NplUiWindowSlot *slot)
{
    if (!slot) return;
    if (slot->gpu && slot->backend && slot->backend->destroy_ctx) {
        slot->backend->destroy_ctx(slot->gpu);
        slot->gpu = NULL;
    }
    if (slot->platform) {
        npl_ui_platform_destroy_window(slot->platform);
        slot->platform = NULL;
    }
    npl_ui_eq_destroy(&slot->eq);
    free(slot);
}

int64_t npl_ui_slot_alloc(NplUiWindowSlot **out_slot)
{
    int i;
    NplUiWindowSlot *slot;
    int64_t handle;

    if (out_slot) *out_slot = NULL;
    slot = (NplUiWindowSlot *)calloc(1, sizeof(*slot));
    if (!slot) return -1;
    if (npl_ui_eq_init(&slot->eq) != 0) {
        free(slot);
        return -1;
    }

    pthread_mutex_lock(&g_ui_lock);
    for (i = 0; i < NPL_UI_MAX_WINDOWS; i++) {
        if (!g_slots[i]) {
            slot->idx = i;
            slot->gen = g_next_gen++;
            if (g_next_gen == 0) g_next_gen = 1;
            slot->active_ops = 1; /* caller owns initial lease */
            g_slots[i] = slot;
            handle = NPL_UI_MAKE_HANDLE(slot->gen, i);
            pthread_mutex_unlock(&g_ui_lock);
            if (out_slot) *out_slot = slot;
            return handle;
        }
    }
    pthread_mutex_unlock(&g_ui_lock);

    npl_ui_eq_destroy(&slot->eq);
    free(slot);
    return -1;
}

NplUiWindowSlot *npl_ui_slot_acquire(int64_t handle)
{
    int idx;
    uint64_t gen;
    NplUiWindowSlot *slot;

    if (handle <= 0) return NULL;
    idx = NPL_UI_HANDLE_IDX(handle);
    gen = NPL_UI_HANDLE_GEN(handle);
    if (idx < 0 || idx >= NPL_UI_MAX_WINDOWS) return NULL;

    pthread_mutex_lock(&g_ui_lock);
    slot = g_slots[idx];
    if (!slot || slot->gen != gen || slot->closing) {
        pthread_mutex_unlock(&g_ui_lock);
        return NULL;
    }
    slot->active_ops++;
    pthread_mutex_unlock(&g_ui_lock);
    return slot;
}

void npl_ui_slot_release(NplUiWindowSlot *slot)
{
    int should_free = 0;
    if (!slot) return;

    pthread_mutex_lock(&g_ui_lock);
    slot->active_ops--;
    if (slot->closing && slot->active_ops <= 0) {
        if (slot->idx >= 0 && slot->idx < NPL_UI_MAX_WINDOWS &&
            g_slots[slot->idx] == slot) {
            g_slots[slot->idx] = NULL;
        }
        should_free = 1;
    }
    pthread_mutex_unlock(&g_ui_lock);

    if (should_free) {
        slot_finalize_unlocked(slot);
    }
}

int npl_ui_slot_close(int64_t handle)
{
    int idx;
    uint64_t gen;
    NplUiWindowSlot *slot;
    int should_free = 0;

    if (handle <= 0) return -1;
    idx = NPL_UI_HANDLE_IDX(handle);
    gen = NPL_UI_HANDLE_GEN(handle);
    if (idx < 0 || idx >= NPL_UI_MAX_WINDOWS) return -1;

    pthread_mutex_lock(&g_ui_lock);
    slot = g_slots[idx];
    if (!slot || slot->gen != gen || slot->closing) {
        pthread_mutex_unlock(&g_ui_lock);
        return -1;
    }
    slot->closing = 1;
    if (slot->active_ops <= 0) {
        g_slots[idx] = NULL;
        should_free = 1;
    }
    pthread_mutex_unlock(&g_ui_lock);

    if (should_free) {
        slot_finalize_unlocked(slot);
    }
    return 0;
}
