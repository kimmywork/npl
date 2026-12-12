/*
 * ui_scene.c — C-owned retained scene pool for L1.
 *
 * Scheme owns the reactive property store and event callbacks; C owns the
 * node pool, persistent layout specs, cached rects, hit-testing and the
 * 120 Hz spring channels.  Nodes are keyed by the Scheme scene-node id; no
 * NPL heap pointer is ever stored here.
 */

#include "ui_internal.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifdef _WIN32
#include <windows.h>
#endif

static NplUiSceneNode *g_nodes;
static int32_t g_cap;
static int g_active_anims;
static int g_active_osc;
static double g_anim_clock;
static double g_last_wall;
static int g_have_wall;

static double scene_wall_seconds(void)
{
#ifdef _WIN32
    LARGE_INTEGER freq, count;
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&count);
    if (freq.QuadPart <= 0) return 0.0;
    return (double)count.QuadPart / (double)freq.QuadPart;
#else
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0.0;
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
#endif
}
static int64_t g_live_window;
static int32_t g_corner_style = 0;
static int32_t g_live_root;
static float g_last_clear_r = 0.04f;
static float g_last_clear_g = 0.04f;
static float g_last_clear_b = 0.06f;
static uint8_t *g_live_draw;
static size_t g_live_draw_cap;

static NplUiSceneNode *scene_node(int32_t id)
{
    if (id <= 0 || id >= g_cap) return NULL;
    return g_nodes[id].used ? &g_nodes[id] : NULL;
}

static int ensure_capacity(int32_t id)
{
    int32_t ncap;
    NplUiSceneNode *nn;
    if (id < g_cap) return 0;
    ncap = g_cap > 0 ? g_cap : 64;
    while (ncap <= id) ncap *= 2;
    nn = (NplUiSceneNode *)realloc(g_nodes, (size_t)ncap * sizeof(*nn));
    if (!nn) return -1;
    memset(nn + g_cap, 0, (size_t)(ncap - g_cap) * sizeof(*nn));
    g_nodes = nn;
    g_cap = ncap;
    return 0;
}

int npl_ui_scene_node_create(int32_t id, int32_t kind)
{
    NplUiSceneNode *n;
    if (id <= 0 || ensure_capacity(id) != 0) return -1;
    n = &g_nodes[id];
    if (n->used) {
        /* Reusing the same id while attached is a caller bug, but replace
         * the bookkeeping rather than leaking the old child array. */
        free(n->children);
        memset(n, 0, sizeof(*n));
    }
    n->used = 1;
    n->kind = kind;
    n->parent = -1;
    n->style.corner_style = -1;
    n->spec.width = -1.0f;
    n->spec.height = -1.0f;
    n->spec.min_w = -1.0f;
    n->spec.min_h = -1.0f;
    n->spec.max_w = -1.0f;
    n->spec.max_h = -1.0f;
    n->spec.flex_basis = -1.0f;
    n->spec.flex_shrink = 1.0f;
    n->sx = 1.0f;
    n->sy = 1.0f;
    n->opacity = 1.0f;
    return 0;
}

int npl_ui_scene_node_set_layout(int32_t id, const uint8_t *spec, size_t len)
{
    NplUiSceneNode *n = scene_node(id);
    if (!n || !spec || len != sizeof(NplUiLayoutNode)) return -1;
    memcpy(&n->spec, spec, sizeof(NplUiLayoutNode));
    return 0;
}

int npl_ui_scene_node_set_meta(int32_t id, int32_t kind, int32_t clip,
                               float scroll_x, float scroll_y)
{
    NplUiSceneNode *n = scene_node(id);
    if (!n) return -1;
    n->kind = kind;
    n->clip = clip != 0;
    n->scroll_x = scroll_x;
    n->scroll_y = scroll_y;
    return 0;
}

int npl_ui_scene_node_set_transform(int32_t id, float tx, float ty,
                                    float sx, float sy, float opacity)
{
    NplUiSceneNode *n = scene_node(id);
    if (!n) return -1;
    n->tx = tx;
    n->ty = ty;
    n->sx = sx;
    n->sy = sy;
    n->opacity = opacity;
    return 0;
}

int npl_ui_scene_node_set_style(int32_t id, const uint8_t *style, size_t len)
{
    NplUiSceneNode *n = scene_node(id);
    if (!n || !style || len != sizeof(NplUiNodeStyle)) return -1;
    memcpy(&n->style, style, sizeof(NplUiNodeStyle));
    return 0;
}

int npl_ui_scene_node_set_text(int32_t id, const char *text, size_t len)
{
    NplUiSceneNode *n = scene_node(id);
    char *copy;
    if (!n || (!text && len > 0)) return -1;
    if ((int32_t)len >= n->text_cap) {
        int32_t ncap = (int32_t)len + 64;
        copy = (char *)realloc(n->text, (size_t)ncap);
        if (!copy) return -1;
        n->text = copy;
        n->text_cap = ncap;
    }
    if (len) memcpy(n->text, text, len);
    n->text_len = (int32_t)len;
    return 0;
}

int npl_ui_scene_node_set_custom_draw(int32_t id, const uint8_t *draw,
                                      size_t len)
{
    NplUiSceneNode *n = scene_node(id);
    uint8_t *copy;
    if (!n || (!draw && len > 0)) return -1;
    if ((int32_t)len >= n->custom_cap) {
        int32_t ncap = (int32_t)len + 256;
        copy = (uint8_t *)realloc(n->custom, (size_t)ncap);
        if (!copy) return -1;
        n->custom = copy;
        n->custom_cap = ncap;
    }
    if (len) memcpy(n->custom, draw, len);
    n->custom_len = (int32_t)len;
    return 0;
}

int npl_ui_scene_node_add_child(int32_t parent, int32_t child)
{
    NplUiSceneNode *p = scene_node(parent);
    NplUiSceneNode *c = scene_node(child);
    int32_t i;
    if (!p || !c || parent == child) return -1;
    for (i = 0; i < p->child_count; i++) {
        if (p->children[i] == child) return 0;
    }
    if (p->child_count >= p->child_cap) {
        int32_t ncap = p->child_cap ? p->child_cap * 2 : 4;
        int32_t *nc = (int32_t *)realloc(p->children,
                                         (size_t)ncap * sizeof(int32_t));
        if (!nc) return -1;
        p->children = nc;
        p->child_cap = ncap;
    }
    p->children[p->child_count++] = child;
    c->parent = parent;
    return 0;
}

int npl_ui_scene_node_remove_child(int32_t parent, int32_t child)
{
    NplUiSceneNode *p = scene_node(parent);
    NplUiSceneNode *c = scene_node(child);
    int32_t i;
    if (!p || !c) return -1;
    for (i = 0; i < p->child_count; i++) {
        if (p->children[i] == child) {
            memmove(&p->children[i], &p->children[i + 1],
                    (size_t)(p->child_count - i - 1) * sizeof(int32_t));
            p->child_count--;
            if (c->parent == parent) c->parent = -1;
            return 0;
        }
    }
    return -1;
}

int npl_ui_scene_node_set_children(int32_t parent, const int32_t *children,
                                   int32_t count)
{
    NplUiSceneNode *p = scene_node(parent);
    int32_t i;
    if (!p || count < 0) return -1;
    for (i = 0; i < p->child_count; i++) {
        NplUiSceneNode *c = scene_node(p->children[i]);
        if (c && c->parent == parent) c->parent = -1;
    }
    p->child_count = 0;
    for (i = 0; i < count; i++) {
        if (npl_ui_scene_node_add_child(parent, children[i]) != 0) return -1;
    }
    return 0;
}

void npl_ui_scene_node_destroy(int32_t id)
{
    NplUiSceneNode *n = scene_node(id);
    int32_t i;
    if (!n) return;
    for (i = 0; i < n->child_count; i++) {
        npl_ui_scene_node_destroy(n->children[i]);
    }
    for (i = 0; i < 4; i++) {
        if (n->anim[i].active) {
            n->anim[i].active = 0;
            if (g_active_anims > 0) g_active_anims--;
        }
        if (n->osc[i].active) {
            n->osc[i].active = 0;
            if (g_active_osc > 0) g_active_osc--;
        }
    }
    free(n->children);
    free(n->text);
    free(n->custom);
    memset(n, 0, sizeof(*n));
}

int npl_ui_scene_layout(int32_t root, float width, float height,
                        const int32_t *handles, int32_t count,
                        uint8_t *out_rects, size_t rects_len,
                        uint8_t *out_transforms, size_t transforms_len)
{
    NplUiLayoutNode *flat;
    NplUiLayoutRect *rects;
    int32_t *idx_of;
    int32_t i;
    int rc;

    if (!scene_node(root) || !handles || count <= 0) return -1;
    if (!out_rects || rects_len < (size_t)count * sizeof(NplUiLayoutRect)) {
        return -1;
    }
    if (!out_transforms || transforms_len < (size_t)count * 8 * sizeof(float)) {
        return -1;
    }

    flat = (NplUiLayoutNode *)calloc((size_t)count, sizeof(*flat));
    idx_of = (int32_t *)malloc((size_t)g_cap * sizeof(int32_t));
    rects = (NplUiLayoutRect *)out_rects;
    if (!flat || !idx_of) {
        free(flat);
        free(idx_of);
        return -1;
    }
    for (i = 0; i < g_cap; i++) idx_of[i] = -1;

    for (i = 0; i < count; i++) {
        NplUiSceneNode *n = scene_node(handles[i]);
        if (!n) {
            free(flat);
            free(idx_of);
            return -1;
        }
        flat[i] = n->spec;
        flat[i].parent_idx = -1;
        idx_of[handles[i]] = i;
    }
    for (i = 0; i < count; i++) {
        NplUiSceneNode *n = scene_node(handles[i]);
        if (n->parent > 0 && n->parent < g_cap) {
            flat[i].parent_idx = idx_of[n->parent];
        }
    }

    rc = npl_ui_layout_solve((const uint8_t *)flat,
                             (size_t)count * sizeof(*flat),
                             width, height, out_rects,
                             (size_t)count * sizeof(*rects));
    if (rc >= 0) {
        for (i = 0; i < count; i++) {
            NplUiSceneNode *n = scene_node(handles[i]);
            float *t = (float *)(out_transforms + (size_t)i * 8 * sizeof(float));
            n->rect = rects[i];
            t[0] = n->tx;
            t[1] = n->ty;
            t[2] = n->sx;
            t[3] = n->sy;
            t[4] = n->rot;
            t[5] = n->opacity;
            t[6] = n->scroll_x;
            t[7] = n->scroll_y;
        }
    }
    free(flat);
    free(idx_of);
    return rc;
}

static int hit_node(int32_t id, float x, float y, float ox, float oy,
                    int portal_mode, int inside_portal)
{
    NplUiSceneNode *n = scene_node(id);
    int32_t i;
    float nx, ny, nw, nh;
    int inside;
    int is_portal;

    if (!n) return 0;
    is_portal = n->kind == 2;
    if (!portal_mode && is_portal) return 0;
    if (portal_mode && !inside_portal && !is_portal) {
        for (i = n->child_count - 1; i >= 0; i--) {
            int hit = hit_node(n->children[i], x, y, ox, oy, 1, 0);
            if (hit) return hit;
        }
        return 0;
    }
    if (n->spec.flags & (1u << 12)) return 0; /* hidden */

    if (n->opacity <= 0.0f) return 0;
    nx = n->rect.x + ox + n->tx;
    ny = n->rect.y + oy + n->ty;
    nw = n->rect.w;
    nh = n->rect.h;
    inside = x >= nx && x <= nx + nw && y >= ny && y <= ny + nh;
    if ((n->clip || n->kind == 3) && !inside) return 0;

    if (is_portal) inside_portal = 1;
    for (i = n->child_count - 1; i >= 0; i--) {
        int hit = hit_node(n->children[i], x, y,
                           nx - n->rect.x + n->scroll_x * -1.0f,
                           ny - n->rect.y - n->scroll_y,
                           portal_mode, inside_portal);
        if (hit) return hit;
    }
    if (!portal_mode || inside_portal) {
        if (inside) return id;
    }
    return 0;
}

int npl_ui_scene_hit_test(int32_t root, float x, float y)
{
    int hit;
    if (!scene_node(root)) return 0;
    hit = hit_node(root, x, y, 0.0f, 0.0f, 1, 0);
    if (hit) return hit;
    return hit_node(root, x, y, 0.0f, 0.0f, 0, 0);
}

static float channel_value(const NplUiSceneNode *n, int channel)
{
    switch (channel) {
        case 0: return n->tx;
        case 1: return n->ty;
        case 2: return n->sx;
        case 3: return n->opacity;
        default: return 0.0f;
    }
}

static void channel_store(NplUiSceneNode *n, int channel, float v)
{
    switch (channel) {
        case 0: n->tx = v; break;
        case 1: n->ty = v; break;
        case 2: n->sx = v; break;
        case 3: n->opacity = v; break;
        default: break;
    }
}

int npl_ui_scene_animate_spring_vel(int32_t id, int32_t channel, float pos,
                                    float vel, float target, float stiffness,
                                    float damping)
{
    NplUiSceneNode *n = scene_node(id);
    if (!n || channel < 0 || channel > 3) return -1;
    n->anim[channel].pos = pos;
    n->anim[channel].vel = vel;
    n->anim[channel].target = target;
    n->anim[channel].stiffness = stiffness > 0.0f ? stiffness : 380.0f;
    n->anim[channel].damping = damping > 0.0f ? damping : 28.0f;
    channel_store(n, channel, pos);
    if (!n->anim[channel].active) {
        n->anim[channel].active = 1;
        g_active_anims++;
    }
    return 0;
}

int npl_ui_scene_animate_spring(int32_t id, int32_t channel, float target,
                                float stiffness, float damping)
{
    NplUiSceneNode *n = scene_node(id);
    if (!n || channel < 0 || channel > 3) return -1;
    if (!n->anim[channel].active) {
        n->anim[channel].pos = channel_value(n, channel);
        n->anim[channel].vel = 0.0f;
        n->anim[channel].active = 1;
        g_active_anims++;
    }
    n->anim[channel].target = target;
    n->anim[channel].stiffness = stiffness > 0.0f ? stiffness : 380.0f;
    n->anim[channel].damping = damping > 0.0f ? damping : 28.0f;
    return 0;
}

int npl_ui_scene_tick(float dt)
{
    int i, c;
    if (!(dt > 0.0f)) dt = 1.0f / 120.0f;
    if (dt > 0.033f) dt = 0.033f;
    if (!(dt > 0.0f)) {
        double now = scene_wall_seconds();
        dt = g_have_wall ? (float)(now - g_last_wall) : 1.0f / 120.0f;
        g_last_wall = now;
        g_have_wall = 1;
    } else {
        g_last_wall = scene_wall_seconds();
        g_have_wall = 1;
    }
    if (!(dt > 0.0f)) dt = 1.0f / 120.0f;
    if (dt > 0.033f) dt = 0.033f;
    for (i = 1; i < g_cap; i++) {
        NplUiSceneNode *n = &g_nodes[i];
        if (!n->used) continue;
        for (c = 0; c < 4; c++) {
            if (n->osc[c].active) {
                channel_store(n, c,
                              n->osc[c].base +
                              n->osc[c].amp *
                                  sinf(n->osc[c].phase +
                                       (float)g_anim_clock * n->osc[c].freq));
                continue;
            }
            if (!n->anim[c].active) continue;
            {
                int steps = (int)ceilf(dt / (1.0f / 240.0f));
                float h = dt / (float)steps;
                int s;
                if (steps < 1) steps = 1;
                if (steps > 8) steps = 8;
                h = dt / (float)steps;
                for (s = 0; s < steps; s++) {
                    float a = -n->anim[c].stiffness *
                                  (n->anim[c].pos - n->anim[c].target) -
                              n->anim[c].damping * n->anim[c].vel;
                    n->anim[c].vel += a * h;
                    n->anim[c].pos += n->anim[c].vel * h;
                }
                channel_store(n, c, n->anim[c].pos);
                if (fabsf(n->anim[c].pos - n->anim[c].target) < 0.001f &&
                    fabsf(n->anim[c].vel) < 0.01f) {
                    channel_store(n, c, n->anim[c].target);
                    n->anim[c].active = 0;
                    n->anim[c].vel = 0.0f;
                    if (g_active_anims > 0) g_active_anims--;
                }
            }
        }
    }
    g_anim_clock += dt;
    return g_active_anims + g_active_osc;
}

int npl_ui_scene_active_anims(void)
{
    return g_active_anims + g_active_osc;
}

void npl_ui_scene_set_corner_style(int32_t corner)
{
    g_corner_style = corner > 0 ? 1 : 0;
}

int npl_ui_scene_oscillate(int32_t id, int32_t channel, float base,
                           float amp, float freq, float phase)
{
    NplUiSceneNode *n = scene_node(id);
    if (!n || channel < 0 || channel > 3) return -1;
    if (!n->osc[channel].active) g_active_osc++;
    if (n->anim[channel].active) {
        n->anim[channel].active = 0;
        n->anim[channel].vel = 0.0f;
        if (g_active_anims > 0) g_active_anims--;
    }
    n->osc[channel].active = 1;
    n->osc[channel].base = base;
    n->osc[channel].amp = amp;
    n->osc[channel].freq = freq;
    n->osc[channel].phase = phase;
    channel_store(n, channel,
                  base + amp * sinf(phase + (float)g_anim_clock * freq));
    return 0;
}

int npl_ui_scene_oscillate_stop(int32_t id, int32_t channel)
{
    NplUiSceneNode *n = scene_node(id);
    if (!n || channel < 0 || channel > 3) return -1;
    if (n->osc[channel].active) {
        n->osc[channel].active = 0;
        if (g_active_osc > 0) g_active_osc--;
    }
    return 0;
}

typedef struct {
    uint8_t *buf;
    size_t len;
    size_t cap;
    int failed;
} SceneWriter;

static void writer_bytes(SceneWriter *w, const void *data, size_t len)
{
    if (w->failed || w->len + len > w->cap) {
        w->failed = 1;
        return;
    }
    memcpy(w->buf + w->len, data, len);
    w->len += len;
}

static void writer_u32(SceneWriter *w, uint32_t v)
{
    writer_bytes(w, &v, 4);
}

static void writer_f32(SceneWriter *w, float v)
{
    writer_bytes(w, &v, 4);
}

static uint32_t alpha_mul(uint32_t color, float opacity)
{
    uint32_t a, na;
    if (opacity >= 0.999f) return color;
    a = color & 0xFFu;
    na = (uint32_t)((float)a * opacity + 0.5f);
    return (color & 0xFFFFFF00u) | na;
}

static void emit_quad(SceneWriter *out, float x, float y, float w, float h,
                      float radius, uint32_t bg, uint32_t bg2,
                      uint32_t border, float border_w, uint32_t shadow,
                      float shadow_blur, float opacity, int32_t corner)
{
    NplUiQuadWire q;
    memset(&q, 0, sizeof(q));
    q.x = x; q.y = y; q.w = w; q.h = h;
    q.r0 = q.r1 = q.r2 = q.r3 = radius;
    q.fill_rgba = alpha_mul(bg, opacity);
    q.fill_rgba2 = alpha_mul(bg2, opacity);
    q.border_rgba = alpha_mul(border, opacity);
    q.shadow_rgba = alpha_mul(shadow, opacity);
    q.border_width = border_w;
    q.shadow_blur = shadow_blur;
    q.shadow_oy = 2.0f;
    q.corner = corner >= 0 ? (uint32_t)corner : (uint32_t)g_corner_style;
    writer_u32(out, NPL_UI_CMD_QUAD);
    writer_bytes(out, &q, sizeof(q));
}

static void emit_glass(SceneWriter *out, float x, float y, float w, float h,
                       float radius, float edge, float strength,
                       float dispersion, uint32_t tint, uint32_t rim,
                       float opacity, int32_t corner)
{
    NplUiGlassWire g;
    memset(&g, 0, sizeof(g));
    g.x = x; g.y = y; g.w = w; g.h = h;
    g.r0 = g.r1 = g.r2 = g.r3 = radius;
    g.tint_rgba = alpha_mul(tint, opacity);
    g.rim_rgba = alpha_mul(rim, opacity);
    g.edge_width = edge;
    g.strength = strength;
    g.dispersion = dispersion;
    g.corner = corner >= 0 ? (uint32_t)corner : (uint32_t)g_corner_style;
    writer_u32(out, NPL_UI_CMD_GLASS);
    writer_bytes(out, &g, sizeof(g));
}

static int g_portal_ids[4096];

static void collect_portals(int32_t id, int *count)
{
    NplUiSceneNode *n = scene_node(id);
    int32_t i;
    if (!n) return;
    if (n->kind == 2) {
        if (*count < (int)(sizeof(g_portal_ids) / sizeof(g_portal_ids[0]))) {
            g_portal_ids[(*count)++] = id;
        }
        return;
    }
    for (i = 0; i < n->child_count; i++) collect_portals(n->children[i], count);
}

static void paint_node(int32_t id, float ox, float oy, float inherited,
                       float scale, uint8_t *glyph_scratch, size_t glyph_cap,
                       SceneWriter *w)
{
    NplUiSceneNode *n = scene_node(id);
    float op, x, y, cx, cy;
    int32_t i;
    int clip;
    if (!n) return;
    if (n->spec.flags & (1u << 12)) return; /* hidden */
    if (n->kind == 2) return;               /* portals handled separately */
    op = inherited * n->opacity;
    if (op <= 0.0f) return;
    x = n->rect.x + ox + n->tx;
    y = n->rect.y + oy + n->ty;
    clip = n->clip || n->kind == 3;
    if (clip) {
        writer_u32(w, NPL_UI_CMD_PUSH_CLIP);
        writer_f32(w, x); writer_f32(w, y);
        writer_f32(w, n->rect.w * n->sx);
        writer_f32(w, n->rect.h * n->sy);
    }
    if (n->style.bg || n->style.border_w > 0.0f || n->style.shadow_blur > 0.0f) {
        emit_quad(w, x, y, n->rect.w * n->sx, n->rect.h * n->sy,
                  n->style.radius, n->style.bg, n->style.bg2,
                  n->style.border, n->style.border_w, n->style.shadow,
                  n->style.shadow_blur, op, n->style.corner_style);
    }
    if (n->style.glass > 0) {
        emit_glass(w, x, y, n->rect.w * n->sx, n->rect.h * n->sy,
                   n->style.radius, n->style.glass_edge,
                   n->style.glass_strength, n->style.glass_dispersion,
                   n->style.glass_tint, n->style.glass_rim, op,
                   n->style.corner_style);
    }
    if (n->kind == 1 && n->text_len > 0 && glyph_scratch) {
        float maxw = n->rect.w;
        uint8_t *glyphs = glyph_scratch;
        uint32_t count = 0;
        if (n->style.wrap >= 2 && n->parent > 0) {
            NplUiSceneNode *p = scene_node(n->parent);
            if (p) {
                float right = p->rect.x + p->rect.w;
                maxw = right > n->rect.x ? right - n->rect.x : n->rect.w;
            }
        }
        if (npl_ui_text_shape_utf8(n->text, (size_t)n->text_len,
                                   n->style.font_size, n->style.weight,
                                   maxw, scale, n->style.wrap,
                                   n->style.family,
                                   glyphs, glyph_cap, &count) >= 0) {
            uint32_t g;
            for (g = 0; g < count; g++) {
                float *r = (float *)(glyphs + (size_t)g * 32);
                NplUiGlyphWire gw;
                memset(&gw, 0, sizeof(gw));
                gw.x = x + r[0] * n->sx;
                gw.y = y + r[1] * n->sy;
                gw.w = r[2] * n->sx;
                gw.h = r[3] * n->sy;
                gw.u0 = r[4]; gw.v0 = r[5]; gw.u1 = r[6]; gw.v1 = r[7];
                gw.color_rgba = alpha_mul(n->style.color, op);
                writer_u32(w, NPL_UI_CMD_GLYPH);
                writer_bytes(w, &gw, sizeof(gw));
            }
        }
    }
    if (n->custom_len > 0 && n->custom) {
        writer_bytes(w, n->custom, (size_t)n->custom_len);
    }
    cx = ox - n->scroll_x + n->tx;
    cy = oy - n->scroll_y + n->ty;
    for (i = 0; i < n->child_count; i++) {
        paint_node(n->children[i], cx, cy, op, scale,
                   glyph_scratch, glyph_cap, w);
    }
    if (clip) writer_u32(w, NPL_UI_CMD_POP_CLIP);
}

int npl_ui_scene_paint(int32_t root, float r, float g, float b, float scale,
                       uint8_t *out, size_t cap)
{
    SceneWriter w;
    uint8_t *glyph_scratch;
    int portal_count = 0;
    int i;
    if (!scene_node(root) || !out) return -1;
    if (!(scale > 0.0f)) scale = 1.0f;
    g_last_clear_r = r;
    g_last_clear_g = g;
    g_last_clear_b = b;
    w.buf = out; w.len = 0; w.cap = cap; w.failed = 0;
    glyph_scratch = (uint8_t *)malloc(32u * 2048u);
    if (!glyph_scratch) return -1;
    writer_u32(&w, NPL_UI_CMD_CLEAR);
    writer_f32(&w, r); writer_f32(&w, g); writer_f32(&w, b);
    writer_f32(&w, 1.0f);
    paint_node(root, 0.0f, 0.0f, 1.0f, scale, glyph_scratch,
               32u * 2048u, &w);
    collect_portals(root, &portal_count);
    for (i = portal_count - 1; i >= 0; i--) {
        /* paint_node skips portal nodes in the normal traversal; the overlay
         * pass must paint their children explicitly. */
        NplUiSceneNode *p = scene_node(g_portal_ids[i]);
        int k;
        if (!p || (p->spec.flags & (1u << 12))) continue;
        for (k = 0; k < p->child_count; k++) {
            paint_node(p->children[k], p->tx, p->ty, p->opacity, scale,
                       glyph_scratch, 32u * 2048u, &w);
        }
    }
    free(glyph_scratch);
    return w.failed ? -1 : (int)w.len;
}

static void count_nodes(int32_t id, int32_t *count)
{
    NplUiSceneNode *n = scene_node(id);
    int32_t i;
    if (!n) return;
    (*count)++;
    for (i = 0; i < n->child_count; i++) count_nodes(n->children[i], count);
}

static void collect_nodes(int32_t id, int32_t *handles, int32_t *at)
{
    NplUiSceneNode *n = scene_node(id);
    int32_t i;
    if (!n) return;
    handles[(*at)++] = id;
    for (i = 0; i < n->child_count; i++) collect_nodes(n->children[i], handles, at);
}

static int layout_all(int32_t root, float w, float h)
{
    int32_t count = 0, at = 0;
    int32_t *handles;
    uint8_t *rects, *xf;
    int rc;
    count_nodes(root, &count);
    if (count <= 0) return -1;
    handles = (int32_t *)malloc((size_t)count * sizeof(int32_t));
    rects = (uint8_t *)malloc((size_t)count * 16);
    xf = (uint8_t *)malloc((size_t)count * 32);
    if (!handles || !rects || !xf) {
        free(handles); free(rects); free(xf);
        return -1;
    }
    collect_nodes(root, handles, &at);
    rc = npl_ui_scene_layout(root, w, h, handles, count,
                             rects, (size_t)count * 16,
                             xf, (size_t)count * 32);
    free(handles); free(rects); free(xf);
    return rc;
}

void npl_ui_scene_bind_window(int64_t window, int32_t root)
{
    g_live_window = window;
    g_live_root = root;
}

void npl_ui_scene_live_resize_cb(void *userdata, int phys_w, int phys_h,
                                 float scale)
{
    NplUiWindowSlot *slot;
    float lw, lh;
    int n;
    (void)userdata;
    if (g_live_window <= 0 || g_live_root <= 0 || phys_w <= 0 || phys_h <= 0) {
        return;
    }
    /* Keep C-owned springs/oscillators alive during the native resize modal
     * loop; the Scheme run loop is blocked while AppKit/DefWindowProc resizes. */
    npl_ui_scene_tick(0.0f);
    if (!(scale > 0.0f)) scale = 1.0f;
    lw = (float)phys_w / scale;
    lh = (float)phys_h / scale;
    slot = npl_ui_slot_acquire(g_live_window);
    if (!slot) return;
    slot->width = phys_w;
    slot->height = phys_h;
    slot->scale = scale;
    if (slot->backend && slot->gpu) {
        slot->backend->resize(slot->gpu, (uint32_t)phys_w, (uint32_t)phys_h);
    }
    layout_all(g_live_root, lw, lh);
    if (!g_live_draw) {
        g_live_draw_cap = 4u * 1024u * 1024u;
        g_live_draw = (uint8_t *)malloc(g_live_draw_cap);
    }
    npl_ui_text_frame_begin();
    n = -1;
    if (g_live_draw) {
        n = npl_ui_scene_paint(g_live_root, g_last_clear_r, g_last_clear_g,
                               g_last_clear_b, scale, g_live_draw,
                               g_live_draw_cap);
        if (n < 0 && g_live_draw_cap < (64u * 1024u * 1024u)) {
            size_t ncap = g_live_draw_cap * 2;
            uint8_t *nb = (uint8_t *)realloc(g_live_draw, ncap);
            if (nb) {
                g_live_draw = nb;
                g_live_draw_cap = ncap;
                n = npl_ui_scene_paint(g_live_root, g_last_clear_r,
                                       g_last_clear_g, g_last_clear_b, scale,
                                       g_live_draw, g_live_draw_cap);
            }
        }
    }
    if (n >= 0 && slot->backend && slot->gpu) {
        npl_ui_text_sync_atlas(slot->gpu, slot->backend);
        slot->backend->submit_frame(slot->gpu, g_live_draw, (size_t)n,
                                    lw, lh, scale);
    }
    npl_ui_text_frame_end();
    npl_ui_slot_release(slot);
}


