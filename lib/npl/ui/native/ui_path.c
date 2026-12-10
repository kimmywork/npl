/*
 * ui_path.c — 2D path builder for CMD_PATH.
 *
 * Input is a compact little-endian command stream:
 *   0 move x y
 *   1 line x y
 *   2 quad cx cy x y
 *   3 cubic c1x c1y c2x c2y x y
 *   4 close
 *   5 arc cx cy r a0 a1   (radians, counter-clockwise)
 *
 * Bezier curves are flattened adaptively (flatness tolerance in logical px),
 * fills use ear clipping, and strokes are emitted as a three-strip ribbon with
 * a one-pixel coverage ramp plus round joins/caps.  No third-party geometry
 * library is used.  Holes and self-intersecting fills are not supported; use
 * separate contours/commands for those.
 */

#include "ui_internal.h"
#include "ui_lucide_icons.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#define PATH_FLAT_TOL 0.20f
#define PATH_MAX_DEPTH 12
#define PATH_JOIN_SEGMENTS 10
#define PATH_FEATHER 0.5f

typedef struct {
    float x, y;
} PathPoint;

typedef struct {
    PathPoint *pts;
    size_t len;
    size_t cap;
    int closed;
} PathContour;

typedef struct {
    PathContour *contours;
    size_t len;
    size_t cap;
    PathPoint cur;
    int have_cur;
} PathBuilder;

typedef struct {
    NplUiPathVertex *v;
    size_t len;
    size_t cap;
    int failed;
} PathOut;

static float read_f32(const uint8_t *p)
{
    float f;
    memcpy(&f, p, 4);
    return f;
}

static uint32_t read_u32(const uint8_t *p)
{
    uint32_t u;
    memcpy(&u, p, 4);
    return u;
}

static int vertex_push(PathOut *out, float x, float y, float cov,
                       uint32_t rgba)
{
    if (out->len >= out->cap) {
        size_t ncap = out->cap ? out->cap * 2 : 512;
        NplUiPathVertex *nv = (NplUiPathVertex *)realloc(
            out->v, ncap * sizeof(*nv));
        if (!nv) { out->failed = 1; return -1; }
        out->v = nv;
        out->cap = ncap;
    }
    out->v[out->len].x = x;
    out->v[out->len].y = y;
    out->v[out->len].coverage = cov;
    out->v[out->len].rgba = rgba;
    out->len++;
    return 0;
}

static void emit_tri(PathOut *out, PathPoint a, PathPoint b, PathPoint c,
                     float ca, float cb, float cc, uint32_t rgba)
{
    if (out->failed) return;
    vertex_push(out, a.x, a.y, ca, rgba);
    vertex_push(out, b.x, b.y, cb, rgba);
    vertex_push(out, c.x, c.y, cc, rgba);
}

static int contour_push(PathContour *c, float x, float y)
{
    if (c->len > 0) {
        PathPoint last = c->pts[c->len - 1];
        float dx = x - last.x, dy = y - last.y;
        if (dx * dx + dy * dy < 1e-8f) return 0;
    }
    if (c->len >= c->cap) {
        size_t ncap = c->cap ? c->cap * 2 : 32;
        PathPoint *np = (PathPoint *)realloc(c->pts, ncap * sizeof(*np));
        if (!np) return -1;
        c->pts = np;
        c->cap = ncap;
    }
    c->pts[c->len].x = x;
    c->pts[c->len].y = y;
    c->len++;
    return 0;
}

static PathContour *builder_new_contour(PathBuilder *b)
{
    PathContour *c;
    if (b->len >= b->cap) {
        size_t ncap = b->cap ? b->cap * 2 : 8;
        PathContour *nc = (PathContour *)realloc(b->contours,
                                                 ncap * sizeof(*nc));
        if (!nc) return NULL;
        b->contours = nc;
        b->cap = ncap;
    }
    c = &b->contours[b->len++];
    memset(c, 0, sizeof(*c));
    return c;
}

static float point_line_distance(PathPoint p, PathPoint a, PathPoint b)
{
    float dx = b.x - a.x, dy = b.y - a.y;
    float len2 = dx * dx + dy * dy;
    float cross;
    if (len2 < 1e-12f) {
        dx = p.x - a.x; dy = p.y - a.y;
        return sqrtf(dx * dx + dy * dy);
    }
    cross = (p.x - a.x) * dy - (p.y - a.y) * dx;
    return fabsf(cross) / sqrtf(len2);
}

static void flatten_quad_rec(PathContour *c, PathPoint p0, PathPoint p1,
                             PathPoint p2, int depth)
{
    if (depth >= PATH_MAX_DEPTH ||
        point_line_distance(p1, p0, p2) <= PATH_FLAT_TOL) {
        contour_push(c, p2.x, p2.y);
        return;
    }
    {
        PathPoint a, b, m;
        a.x = (p0.x + p1.x) * 0.5f;
        a.y = (p0.y + p1.y) * 0.5f;
        b.x = (p1.x + p2.x) * 0.5f;
        b.y = (p1.y + p2.y) * 0.5f;
        m.x = (a.x + b.x) * 0.5f;
        m.y = (a.y + b.y) * 0.5f;
        flatten_quad_rec(c, p0, a, m, depth + 1);
        flatten_quad_rec(c, m, b, p2, depth + 1);
    }
}

static void flatten_cubic_rec(PathContour *c, PathPoint p0, PathPoint p1,
                              PathPoint p2, PathPoint p3, int depth)
{
    float d1 = point_line_distance(p1, p0, p3);
    float d2 = point_line_distance(p2, p0, p3);
    if (depth >= PATH_MAX_DEPTH ||
        (d1 <= PATH_FLAT_TOL && d2 <= PATH_FLAT_TOL)) {
        contour_push(c, p3.x, p3.y);
        return;
    }
    {
        PathPoint a, b, cc, d, e, f, m;
        a.x = (p0.x + p1.x) * 0.5f;
        a.y = (p0.y + p1.y) * 0.5f;
        b.x = (p1.x + p2.x) * 0.5f;
        b.y = (p1.y + p2.y) * 0.5f;
        cc.x = (p2.x + p3.x) * 0.5f;
        cc.y = (p2.y + p3.y) * 0.5f;
        d.x = (a.x + b.x) * 0.5f;
        d.y = (a.y + b.y) * 0.5f;
        e.x = (b.x + cc.x) * 0.5f;
        e.y = (b.y + cc.y) * 0.5f;
        f.x = (d.x + e.x) * 0.5f;
        f.y = (d.y + e.y) * 0.5f;
        (void)m;
        flatten_cubic_rec(c, p0, a, d, f, depth + 1);
        flatten_cubic_rec(c, f, e, cc, p3, depth + 1);
    }
}

static void flatten_arc(PathContour *c, PathPoint cur, PathPoint center,
                        float radius, float a0, float a1, int have_cur)
{
    float sweep = a1 - a0;
    float step, n, i;
    if (radius <= 0.0f || fabsf(sweep) < 1e-6f) {
        contour_push(c, cur.x, cur.y);
        return;
    }
    {
        float tol = PATH_FLAT_TOL > radius * 0.5f ? radius * 0.5f
                                                  : PATH_FLAT_TOL;
        float max_step = 2.0f * acosf(1.0f - tol / radius);
        if (max_step < 1e-4f) max_step = 1e-4f;
        step = max_step;
    }
    n = ceilf(fabsf(sweep) / step);
    if (n < 2.0f) n = 2.0f;
    if (n > 720.0f) n = 720.0f;
    if (!have_cur) {
        PathPoint start;
        start.x = center.x + cosf(a0) * radius;
        start.y = center.y + sinf(a0) * radius;
        contour_push(c, start.x, start.y);
    } else {
        PathPoint start;
        start.x = center.x + cosf(a0) * radius;
        start.y = center.y + sinf(a0) * radius;
        contour_push(c, start.x, start.y);
    }
    for (i = 1.0f; i <= n; i += 1.0f) {
        float a = a0 + sweep * (i / n);
        contour_push(c, center.x + cosf(a) * radius,
                     center.y + sinf(a) * radius);
    }
}

static float cross3(PathPoint a, PathPoint b, PathPoint c)
{
    return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
}

static int point_in_tri(PathPoint p, PathPoint a, PathPoint b, PathPoint c)
{
    float d1 = cross3(a, b, p);
    float d2 = cross3(b, c, p);
    float d3 = cross3(c, a, p);
    int neg = d1 < 0.0f || d2 < 0.0f || d3 < 0.0f;
    int pos = d1 > 0.0f || d2 > 0.0f || d3 > 0.0f;
    return !(neg && pos);
}

static float contour_area(const PathContour *c)
{
    float area = 0.0f;
    size_t i;
    for (i = 0; i < c->len; i++) {
        size_t j = (i + 1) % c->len;
        area += c->pts[i].x * c->pts[j].y - c->pts[j].x * c->pts[i].y;
    }
    return area * 0.5f;
}

static void fill_contour(PathOut *out, const PathContour *c, uint32_t rgba)
{
    int *idx;
    size_t n = c->len;
    size_t remain;
    if (n < 3 || out->failed) return;
    idx = (int *)malloc(n * sizeof(int));
    if (!idx) { out->failed = 1; return; }
    for (size_t i = 0; i < n; i++) {
        idx[i] = contour_area(c) >= 0.0f ? (int)i : (int)(n - 1 - i);
    }
    remain = n;
    while (remain > 3) {
        int ear = -1;
        for (size_t i = 0; i < remain; i++) {
            int i0 = idx[(i + remain - 1) % remain];
            int i1 = idx[i];
            int i2 = idx[(i + 1) % remain];
            PathPoint a = c->pts[i0], b = c->pts[i1], d = c->pts[i2];
            int inside = 0;
            if (cross3(a, b, d) <= 0.0f) continue;
            for (size_t k = 0; k < remain; k++) {
                int ik = idx[k];
                if (ik == i0 || ik == i1 || ik == i2) continue;
                if (point_in_tri(c->pts[ik], a, b, d)) { inside = 1; break; }
            }
            if (!inside) { ear = (int)i; break; }
        }
        if (ear < 0) break;
        {
            int i0 = idx[(ear + remain - 1) % remain];
            int i1 = idx[ear];
            int i2 = idx[(ear + 1) % remain];
            emit_tri(out, c->pts[i0], c->pts[i1], c->pts[i2],
                     1.0f, 1.0f, 1.0f, rgba);
            memmove(&idx[ear], &idx[ear + 1],
                    (remain - (size_t)ear - 1) * sizeof(int));
            remain--;
        }
    }
    if (remain == 3) {
        emit_tri(out, c->pts[idx[0]], c->pts[idx[1]], c->pts[idx[2]],
                 1.0f, 1.0f, 1.0f, rgba);
    }
    free(idx);
}

/* One-pixel outward feather so filled edges fade instead of stair-stepping. */
static void fill_feather(PathOut *out, const PathContour *c, uint32_t rgba)
{
    size_t i;
    float sign = contour_area(c) >= 0.0f ? 1.0f : -1.0f;
    for (i = 0; i < c->len; i++) {
        PathPoint a = c->pts[i];
        PathPoint b = c->pts[(i + 1) % c->len];
        float dx = b.x - a.x, dy = b.y - a.y;
        float len = sqrtf(dx * dx + dy * dy);
        PathPoint oa, ob;
        if (len < 1e-6f) continue;
        oa.x = a.x + (dy / len) * PATH_FEATHER * sign;
        oa.y = a.y - (dx / len) * PATH_FEATHER * sign;
        ob.x = b.x + (dy / len) * PATH_FEATHER * sign;
        ob.y = b.y - (dx / len) * PATH_FEATHER * sign;
        emit_tri(out, a, b, ob, 1.0f, 1.0f, 0.0f, rgba);
        emit_tri(out, a, ob, oa, 1.0f, 0.0f, 0.0f, rgba);
    }
}

static void emit_ribbon(PathOut *out, PathPoint a, PathPoint b, float hw,
                        uint32_t rgba)
{
    float dx = b.x - a.x, dy = b.y - a.y;
    float len2 = dx * dx + dy * dy;
    float len, nx, ny;
    float inner, outer;
    PathPoint oa0, ia0, ia1, oa1;
    if (len2 < 1e-12f) return;
    len = sqrtf(len2);
    nx = dy / len;
    ny = -dx / len;
    outer = hw + PATH_FEATHER;
    inner = hw > PATH_FEATHER ? hw - PATH_FEATHER : 0.0f;
    oa0.x = b.x + nx * outer; oa0.y = b.y + ny * outer;
    ia0.x = b.x + nx * inner; ia0.y = b.y + ny * inner;
    ia1.x = b.x - nx * inner; ia1.y = b.y - ny * inner;
    oa1.x = b.x - nx * outer; oa1.y = b.y - ny * outer;
    {
        PathPoint oa0a, ia0a, ia1a, oa1a;
        oa0a.x = a.x + nx * outer; oa0a.y = a.y + ny * outer;
        ia0a.x = a.x + nx * inner; ia0a.y = a.y + ny * inner;
        ia1a.x = a.x - nx * inner; ia1a.y = a.y - ny * inner;
        oa1a.x = a.x - nx * outer; oa1a.y = a.y - ny * outer;
        /* +normal feather band */
        emit_tri(out, oa0a, oa0, ia0, 0.0f, 0.0f, 1.0f, rgba);
        emit_tri(out, oa0a, ia0, ia0a, 0.0f, 1.0f, 1.0f, rgba);
        /* solid core */
        emit_tri(out, ia0a, ia0, ia1, 1.0f, 1.0f, 1.0f, rgba);
        emit_tri(out, ia0a, ia1, ia1a, 1.0f, 1.0f, 1.0f, rgba);
        /* -normal feather band */
        emit_tri(out, ia1a, ia1, oa1, 1.0f, 1.0f, 0.0f, rgba);
        emit_tri(out, ia1a, oa1, oa1a, 1.0f, 0.0f, 0.0f, rgba);
    }
}

static void emit_join(PathOut *out, PathPoint center, float hw, uint32_t rgba)
{
    float inner = hw > PATH_FEATHER ? hw - PATH_FEATHER : 0.0f;
    float outer = hw + PATH_FEATHER;
    int i;
    for (i = 0; i < PATH_JOIN_SEGMENTS; i++) {
        float a0 = (float)i / PATH_JOIN_SEGMENTS * 6.28318530718f;
        float a1 = (float)(i + 1) / PATH_JOIN_SEGMENTS * 6.28318530718f;
        PathPoint i0, i1, o0, o1;
        i0.x = center.x + cosf(a0) * inner;
        i0.y = center.y + sinf(a0) * inner;
        i1.x = center.x + cosf(a1) * inner;
        i1.y = center.y + sinf(a1) * inner;
        o0.x = center.x + cosf(a0) * outer;
        o0.y = center.y + sinf(a0) * outer;
        o1.x = center.x + cosf(a1) * outer;
        o1.y = center.y + sinf(a1) * outer;
        emit_tri(out, i0, i1, o1, 1.0f, 1.0f, 0.0f, rgba);
        emit_tri(out, i0, o1, o0, 1.0f, 0.0f, 0.0f, rgba);
        if (inner > 0.0f) {
            emit_tri(out, center, i0, i1, 1.0f, 1.0f, 1.0f, rgba);
        }
    }
}

static void stroke_contour(PathOut *out, const PathContour *c, float width,
                           uint32_t rgba)
{
    float hw = width * 0.5f;
    size_t count = c->len;
    size_t i;
    if (count < 2 || width <= 0.0f) return;
    if (c->closed) {
        for (i = 0; i < count; i++) {
            emit_ribbon(out, c->pts[i], c->pts[(i + 1) % count], hw, rgba);
            emit_join(out, c->pts[i], hw, rgba);
        }
    } else {
        for (i = 0; i + 1 < count; i++) {
            emit_ribbon(out, c->pts[i], c->pts[i + 1], hw, rgba);
        }
        for (i = 0; i < count; i++) {
            emit_join(out, c->pts[i], hw, rgba);
        }
    }
}

typedef struct {
    float sx, sy, ox, oy;
} PathXf;

static int path_build_xf(const uint8_t *cmds, size_t len, PathXf xf,
                         uint32_t color, float stroke_width, int fill,
                         uint8_t *out, size_t out_cap, uint32_t *out_count)
{
    PathBuilder b;
    PathOut vo;
    size_t pos = 0;
    size_t i;
    if (!cmds || !out || !out_count || len % 4 != 0) return -1;
    memset(&b, 0, sizeof(b));
    memset(&vo, 0, sizeof(vo));
#define PX(k) (xf.sx * read_f32(cmds + pos + (k)) + xf.ox)
#define PY(k) (xf.sy * read_f32(cmds + pos + (k)) + xf.oy)
    while (pos + 4 <= len) {
        uint32_t op = read_u32(cmds + pos);
        pos += 4;
        if (op == NPL_UI_PATH_MOVE) {
            if (pos + 8 > len) break;
            b.cur.x = PX(0);
            b.cur.y = PY(4);
            pos += 8;
            b.have_cur = 1;
            if (!builder_new_contour(&b)) { vo.failed = 1; break; }
            contour_push(&b.contours[b.len - 1], b.cur.x, b.cur.y);
        } else if (op == NPL_UI_PATH_LINE) {
            if (pos + 8 > len) break;
            b.cur.x = PX(0);
            b.cur.y = PY(4);
            pos += 8;
            if (b.len == 0) { vo.failed = 1; break; }
            contour_push(&b.contours[b.len - 1], b.cur.x, b.cur.y);
        } else if (op == NPL_UI_PATH_QUAD) {
            PathPoint c, d;
            if (pos + 16 > len || b.len == 0) break;
            c.x = PX(0); c.y = PY(4);
            d.x = PX(8); d.y = PY(12);
            pos += 16;
            flatten_quad_rec(&b.contours[b.len - 1], b.cur, c, d, 0);
            b.cur = d;
        } else if (op == NPL_UI_PATH_CUBIC) {
            PathPoint c, d, e;
            if (pos + 24 > len || b.len == 0) break;
            c.x = PX(0); c.y = PY(4);
            d.x = PX(8); d.y = PY(12);
            e.x = PX(16); e.y = PY(20);
            pos += 24;
            flatten_cubic_rec(&b.contours[b.len - 1], b.cur, c, d, e, 0);
            b.cur = e;
        } else if (op == NPL_UI_PATH_CLOSE) {
            if (b.len) b.contours[b.len - 1].closed = 1;
        } else if (op == NPL_UI_PATH_ARC) {
            PathPoint center;
            float radius, a0, a1;
            if (pos + 20 > len) break;
            center.x = PX(0);
            center.y = PY(4);
            radius = read_f32(cmds + pos + 8) * xf.sx;
            a0 = read_f32(cmds + pos + 12);
            a1 = read_f32(cmds + pos + 16);
            pos += 20;
            if (b.len == 0) {
                if (!builder_new_contour(&b)) { vo.failed = 1; break; }
                b.have_cur = 0;
            }
            flatten_arc(&b.contours[b.len - 1], b.cur, center, radius,
                        a0, a1, b.have_cur);
            b.cur.x = center.x + cosf(a1) * radius;
            b.cur.y = center.y + sinf(a1) * radius;
            b.have_cur = 1;
        } else {
            break;
        }
    }
#undef PX
#undef PY
    for (i = 0; i < b.len; i++) {
        if (fill) fill_contour(&vo, &b.contours[i], color);
        if (fill) fill_feather(&vo, &b.contours[i], color);
        if (stroke_width > 0.0f)
            stroke_contour(&vo, &b.contours[i], stroke_width, color);
    }
    for (i = 0; i < b.len; i++) free(b.contours[i].pts);
    free(b.contours);
    if (vo.failed) { free(vo.v); return -1; }
    if (vo.len * sizeof(NplUiPathVertex) > out_cap) {
        free(vo.v);
        return -1;
    }
    if (vo.len) {
        memcpy(out, vo.v, vo.len * sizeof(NplUiPathVertex));
    }
    *out_count = (uint32_t)vo.len;
    free(vo.v);
    return 0;
}

int npl_ui_path_build(const uint8_t *cmds, size_t len,
                      uint32_t color, float stroke_width, int fill,
                      uint8_t *out, size_t out_cap, uint32_t *out_count)
{
    PathXf xf = {1.0f, 1.0f, 0.0f, 0.0f};
    return path_build_xf(cmds, len, xf, color, stroke_width, fill,
                         out, out_cap, out_count);
}

int npl_ui_icon_build(int32_t icon_id, float x, float y, float w, float h,
                      uint32_t color, float stroke, uint8_t *out,
                      size_t out_cap, uint32_t *out_count)
{
    PathXf xf;
    float scale;
    size_t i;
    if (!out || !out_count || icon_id < 0 || icon_id >= NPL_UI_ICON_COUNT ||
        w <= 0.0f || h <= 0.0f) {
        return -1;
    }
    scale = (w < h ? w : h) / 24.0f;
    xf.sx = scale;
    xf.sy = scale;
    xf.ox = x + (w - 24.0f * scale) * 0.5f;
    xf.oy = y + (h - 24.0f * scale) * 0.5f;
    /* Path data is 1/4 the size of the output buffer in uint32 entries;
     * npl_ui_path_build re-checks the byte capacity. */
    i = (size_t)npl_ui_icon_table[icon_id].count;
    return path_build_xf((const uint8_t *)npl_ui_icon_table[icon_id].cmds,
                         i * sizeof(uint32_t), xf, color, stroke * scale, 0,
                         out, out_cap, out_count);
}
