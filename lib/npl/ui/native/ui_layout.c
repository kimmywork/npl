/*
 * ui_layout.c — Zero-GC Arena Flexbox + Grid layout solver for L0.
 *
 * Input:  array of NplUiLayoutNode (96 bytes each, flat bytevector).
 * Output: array of NplUiLayoutRect (16 bytes each: x, y, w, h).
 */

#include "ui_internal.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    int32_t parent_idx;
    uint32_t flags;
    int32_t grid_cols;
    float width;
    float height;
    float min_w;
    float min_h;
    float max_w;
    float max_h;
    float flex_grow;
    float flex_shrink;
    float flex_basis;
    float gap;
    float pad_l;
    float pad_t;
    float pad_r;
    float pad_b;
    float mar_l;
    float mar_t;
    float mar_r;
    float mar_b;
    float content_w;
    float content_h;
    float pos_x;
    float pos_y;
} NplUiLayoutNode;

typedef struct {
    float x, y, w, h;
} NplUiLayoutRect;

#define LAYOUT_DIR_COL(f)     (((f) & 1u) != 0)
#define LAYOUT_JUSTIFY(f)     (((f) >> 1) & 7u)
#define LAYOUT_ALIGN_ITEMS(f) (((f) >> 4) & 7u)
#define LAYOUT_ALIGN_SELF(f)  (((f) >> 7) & 7u)
#define LAYOUT_IS_GRID(f)     (((f) & (1u << 10)) != 0)
#define LAYOUT_IS_ABS(f)      (((f) & (1u << 11)) != 0)
#define LAYOUT_IS_HIDDEN(f)   (((f) & (1u << 12)) != 0)

static float clamp_dim(float v, float mn, float mx)
{
    if (mn >= 0.0f && v < mn) v = mn;
    if (mx >= 0.0f && v > mx) v = mx;
    return v < 0.0f ? 0.0f : v;
}

typedef struct {
    const NplUiLayoutNode *nodes;
    int count;
    int *first_child;
    int *next_sibling;
    float *intr_w;
    float *intr_h;
    NplUiLayoutRect *rects;
} LayoutCtx;

static void compute_intrinsic(LayoutCtx *lc, int idx)
{
    const NplUiLayoutNode *n = &lc->nodes[idx];
    int is_col = LAYOUT_DIR_COL(n->flags);
    int is_grid = LAYOUT_IS_GRID(n->flags);
    int child;
    int flow_count = 0;
    float sum_main = 0.0f;
    float max_cross = 0.0f;
    float w, h;

    if (LAYOUT_IS_HIDDEN(n->flags)) {
        lc->intr_w[idx] = 0.0f;
        lc->intr_h[idx] = 0.0f;
        return;
    }

    for (child = lc->first_child[idx]; child >= 0; child = lc->next_sibling[child]) {
        const NplUiLayoutNode *cn = &lc->nodes[child];
        compute_intrinsic(lc, child);
        if (LAYOUT_IS_ABS(cn->flags) || LAYOUT_IS_HIDDEN(cn->flags)) continue;
        flow_count++;
        {
            float cw = lc->intr_w[child] + cn->mar_l + cn->mar_r;
            float ch = lc->intr_h[child] + cn->mar_t + cn->mar_b;
            if (is_grid) {
                if (cw > max_cross) max_cross = cw;
                sum_main += ch;
            } else if (is_col) {
                sum_main += ch;
                if (cw > max_cross) max_cross = cw;
            } else {
                sum_main += cw;
                if (ch > max_cross) max_cross = ch;
            }
        }
    }

    if (flow_count > 1 && !is_grid) {
        sum_main += n->gap * (float)(flow_count - 1);
    }

    if (is_grid) {
        int cols = n->grid_cols > 0 ? n->grid_cols : 1;
        int rows = (flow_count + cols - 1) / cols;
        float gw = max_cross * (float)cols + (cols > 1 ? n->gap * (float)(cols - 1) : 0.0f);
        float gh = rows > 0 ? (sum_main / (float)cols) + (rows > 1 ? n->gap * (float)(rows - 1) : 0.0f) : 0.0f;
        w = n->width >= 0.0f ? n->width : (fmaxf(gw, n->content_w) + n->pad_l + n->pad_r);
        h = n->height >= 0.0f ? n->height : (fmaxf(gh, n->content_h) + n->pad_t + n->pad_b);
    } else if (is_col) {
        float cw = fmaxf(max_cross, n->content_w) + n->pad_l + n->pad_r;
        float ch = fmaxf(sum_main, n->content_h) + n->pad_t + n->pad_b;
        w = n->width >= 0.0f ? n->width : cw;
        h = n->height >= 0.0f ? n->height : ch;
    } else {
        float cw = fmaxf(sum_main, n->content_w) + n->pad_l + n->pad_r;
        float ch = fmaxf(max_cross, n->content_h) + n->pad_t + n->pad_b;
        w = n->width >= 0.0f ? n->width : cw;
        h = n->height >= 0.0f ? n->height : ch;
    }

    lc->intr_w[idx] = clamp_dim(w, n->min_w, n->max_w);
    lc->intr_h[idx] = clamp_dim(h, n->min_h, n->max_h);
}

static void layout_node(LayoutCtx *lc, int idx, float x, float y, float w, float h)
{
    const NplUiLayoutNode *n = &lc->nodes[idx];
    float inner_x, inner_y, inner_w, inner_h;
    int is_col = LAYOUT_DIR_COL(n->flags);
    int is_grid = LAYOUT_IS_GRID(n->flags);
    uint32_t justify = LAYOUT_JUSTIFY(n->flags);
    uint32_t align_items = LAYOUT_ALIGN_ITEMS(n->flags);
    int child;
    int flow_count = 0;

    if (LAYOUT_IS_HIDDEN(n->flags)) {
        lc->rects[idx].x = x;
        lc->rects[idx].y = y;
        lc->rects[idx].w = 0.0f;
        lc->rects[idx].h = 0.0f;
        return;
    }

    w = clamp_dim(w, n->min_w, n->max_w);
    h = clamp_dim(h, n->min_h, n->max_h);
    lc->rects[idx].x = x;
    lc->rects[idx].y = y;
    lc->rects[idx].w = w;
    lc->rects[idx].h = h;

    inner_x = x + n->pad_l;
    inner_y = y + n->pad_t;
    inner_w = fmaxf(0.0f, w - n->pad_l - n->pad_r);
    inner_h = fmaxf(0.0f, h - n->pad_t - n->pad_b);

    /* Position absolute children first */
    for (child = lc->first_child[idx]; child >= 0; child = lc->next_sibling[child]) {
        const NplUiLayoutNode *cn = &lc->nodes[child];
        if (LAYOUT_IS_HIDDEN(cn->flags)) {
            layout_node(lc, child, inner_x, inner_y, 0.0f, 0.0f);
            continue;
        }
        if (LAYOUT_IS_ABS(cn->flags)) {
            float cw = cn->width >= 0.0f ? cn->width : lc->intr_w[child];
            float ch = cn->height >= 0.0f ? cn->height : lc->intr_h[child];
            layout_node(lc, child, inner_x + cn->pos_x + cn->mar_l,
                        inner_y + cn->pos_y + cn->mar_t, cw, ch);
        } else {
            flow_count++;
        }
    }

    if (flow_count == 0) return;

    if (is_grid) {
        int cols = n->grid_cols > 0 ? n->grid_cols : 1;
        float cell_w = fmaxf(0.0f, (inner_w - n->gap * (float)(cols - 1)) / (float)cols);
        int col_i = 0;
        float cur_y = inner_y;
        float row_h = 0.0f;

        for (child = lc->first_child[idx]; child >= 0; child = lc->next_sibling[child]) {
            const NplUiLayoutNode *cn = &lc->nodes[child];
            float ch;
            if (LAYOUT_IS_ABS(cn->flags) || LAYOUT_IS_HIDDEN(cn->flags)) continue;
            ch = cn->height >= 0.0f ? cn->height : lc->intr_h[child];
            layout_node(lc, child,
                        inner_x + (float)col_i * (cell_w + n->gap) + cn->mar_l,
                        cur_y + cn->mar_t,
                        fmaxf(0.0f, cell_w - cn->mar_l - cn->mar_r), ch);
            if (ch + cn->mar_t + cn->mar_b > row_h) {
                row_h = ch + cn->mar_t + cn->mar_b;
            }
            col_i++;
            if (col_i >= cols) {
                col_i = 0;
                cur_y += row_h + n->gap;
                row_h = 0.0f;
            }
        }
        return;
    }

    /* Flexbox pass */
    {
        float avail_main = is_col ? inner_h : inner_w;
        float avail_cross = is_col ? inner_w : inner_h;
        float total_basis = 0.0f;
        float total_grow = 0.0f;
        float total_shrink = 0.0f;
        float total_gaps = flow_count > 1 ? n->gap * (float)(flow_count - 1) : 0.0f;
        float free_space;
        float cursor = 0.0f;
        float extra_gap = 0.0f;

        for (child = lc->first_child[idx]; child >= 0; child = lc->next_sibling[child]) {
            const NplUiLayoutNode *cn = &lc->nodes[child];
            float basis, mar;
            if (LAYOUT_IS_ABS(cn->flags) || LAYOUT_IS_HIDDEN(cn->flags)) continue;
            basis = cn->flex_basis >= 0.0f
                ? cn->flex_basis
                : (is_col ? lc->intr_h[child] : lc->intr_w[child]);
            mar = is_col ? (cn->mar_t + cn->mar_b) : (cn->mar_l + cn->mar_r);
            total_basis += basis + mar;
            if (cn->flex_grow > 0.0f) total_grow += cn->flex_grow;
            if (cn->flex_shrink > 0.0f) total_shrink += cn->flex_shrink;
        }

        free_space = avail_main - total_basis - total_gaps;

        if (free_space > 0.0f && total_grow == 0.0f) {
            if (justify == 1) { /* center */
                cursor = free_space * 0.5f;
            } else if (justify == 2) { /* end */
                cursor = free_space;
            } else if (justify == 3 && flow_count > 1) { /* space-between */
                extra_gap = free_space / (float)(flow_count - 1);
            } else if (justify == 4) { /* space-around */
                extra_gap = free_space / (float)flow_count;
                cursor = extra_gap * 0.5f;
            }
        }

        for (child = lc->first_child[idx]; child >= 0; child = lc->next_sibling[child]) {
            const NplUiLayoutNode *cn = &lc->nodes[child];
            float main_sz, cross_sz, cross_off = 0.0f;
            uint32_t aself;
            uint32_t align;
            if (LAYOUT_IS_ABS(cn->flags) || LAYOUT_IS_HIDDEN(cn->flags)) continue;

            main_sz = cn->flex_basis >= 0.0f
                ? cn->flex_basis
                : (is_col ? lc->intr_h[child] : lc->intr_w[child]);
            if (free_space > 0.0f && total_grow > 0.0f && cn->flex_grow > 0.0f) {
                main_sz += free_space * (cn->flex_grow / total_grow);
            } else if (free_space < 0.0f && total_shrink > 0.0f && cn->flex_shrink > 0.0f) {
                main_sz += free_space * (cn->flex_shrink / total_shrink);
            }
            if (main_sz < 0.0f) main_sz = 0.0f;

            aself = LAYOUT_ALIGN_SELF(cn->flags);
            align = aself > 0 ? (aself - 1) : align_items;

            if (is_col) {
                float mar_cross = cn->mar_l + cn->mar_r;
                if (align == 0 && cn->width < 0.0f) {
                    cross_sz = fmaxf(0.0f, avail_cross - mar_cross);
                } else {
                    cross_sz = lc->intr_w[child];
                }
                if (align == 2) cross_off = (avail_cross - cross_sz - mar_cross) * 0.5f;
                else if (align == 3) cross_off = avail_cross - cross_sz - mar_cross;
                if (cross_off < 0.0f) cross_off = 0.0f;

                layout_node(lc, child,
                            inner_x + cross_off + cn->mar_l,
                            inner_y + cursor + cn->mar_t,
                            cross_sz, main_sz);
                cursor += main_sz + cn->mar_t + cn->mar_b + n->gap + extra_gap;
            } else {
                float mar_cross = cn->mar_t + cn->mar_b;
                if (align == 0 && cn->height < 0.0f) {
                    cross_sz = fmaxf(0.0f, avail_cross - mar_cross);
                } else {
                    cross_sz = lc->intr_h[child];
                }
                if (align == 2) cross_off = (avail_cross - cross_sz - mar_cross) * 0.5f;
                else if (align == 3) cross_off = avail_cross - cross_sz - mar_cross;
                if (cross_off < 0.0f) cross_off = 0.0f;

                layout_node(lc, child,
                            inner_x + cursor + cn->mar_l,
                            inner_y + cross_off + cn->mar_t,
                            main_sz, cross_sz);
                cursor += main_sz + cn->mar_l + cn->mar_r + n->gap + extra_gap;
            }
        }
    }
}

int npl_ui_layout_solve(const uint8_t *in_nodes, size_t in_len,
                        float root_w, float root_h,
                        uint8_t *out_rects, size_t out_len)
{
    int count, i;
    LayoutCtx lc;
    int *last_child;

    if (!in_nodes || !out_rects) return -1;
    if (in_len % sizeof(NplUiLayoutNode) != 0) return -1;
    count = (int)(in_len / sizeof(NplUiLayoutNode));
    if (count == 0) return 0;
    if (out_len < (size_t)count * sizeof(NplUiLayoutRect)) return -1;

    lc.nodes = (const NplUiLayoutNode *)in_nodes;
    lc.count = count;
    lc.first_child = (int *)malloc((size_t)count * sizeof(int));
    lc.next_sibling = (int *)malloc((size_t)count * sizeof(int));
    last_child = (int *)malloc((size_t)count * sizeof(int));
    lc.intr_w = (float *)calloc((size_t)count, sizeof(float));
    lc.intr_h = (float *)calloc((size_t)count, sizeof(float));
    lc.rects = (NplUiLayoutRect *)out_rects;

    if (!lc.first_child || !lc.next_sibling || !last_child || !lc.intr_w || !lc.intr_h) {
        free(lc.first_child);
        free(lc.next_sibling);
        free(last_child);
        free(lc.intr_w);
        free(lc.intr_h);
        return -1;
    }

    for (i = 0; i < count; i++) {
        lc.first_child[i] = -1;
        lc.next_sibling[i] = -1;
        last_child[i] = -1;
    }

    for (i = 0; i < count; i++) {
        int p = lc.nodes[i].parent_idx;
        if (p >= 0 && p < count && p != i) {
            if (lc.first_child[p] < 0) {
                lc.first_child[p] = i;
            } else {
                lc.next_sibling[last_child[p]] = i;
            }
            last_child[p] = i;
        }
    }

    for (i = 0; i < count; i++) {
        if (lc.nodes[i].parent_idx < 0) {
            float rw = lc.nodes[i].width >= 0.0f ? lc.nodes[i].width : root_w;
            float rh = lc.nodes[i].height >= 0.0f ? lc.nodes[i].height : root_h;
            compute_intrinsic(&lc, i);
            layout_node(&lc, i, 0.0f, 0.0f, rw, rh);
        }
    }

    free(lc.first_child);
    free(lc.next_sibling);
    free(last_child);
    free(lc.intr_w);
    free(lc.intr_h);
    return count;
}
