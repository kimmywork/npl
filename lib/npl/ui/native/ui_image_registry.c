/*
 * ui_image_registry.c — persistent raw RGBA image registry for CMD_IMAGE.
 *
 * v1 accepts tightly packed 8-bit RGBA pixels (not PNG/JPEG decode).  The
 * renderer uploads pixels to GPU textures per rendering context; ids are
 * stable and monotonically increasing.
 */

#include "ui_internal.h"

#include <stdlib.h>
#include <string.h>

#define NPL_UI_MAX_IMAGES 256

typedef struct {
    int used;
    uint32_t w, h;
    uint8_t *rgba;
    size_t len;
} NplUiImage;

static NplUiImage g_images[NPL_UI_MAX_IMAGES];
static int32_t g_next_image = 1;

int32_t npl_ui_image_create(uint32_t w, uint32_t h, const uint8_t *rgba,
                            size_t len)
{
    int32_t id;
    NplUiImage *img;
    size_t need;
    if (w == 0 || h == 0 || !rgba) return -1;
    if ((size_t)w * (size_t)h > SIZE_MAX / 4u) return -1;
    need = (size_t)w * (size_t)h * 4u;
    if (len != need) return -1;
    if (g_next_image >= NPL_UI_MAX_IMAGES) return -1;
    id = g_next_image++;
    img = &g_images[id];
    memset(img, 0, sizeof(*img));
    img->rgba = (uint8_t *)malloc(need);
    if (!img->rgba) return -1;
    memcpy(img->rgba, rgba, need);
    img->w = w;
    img->h = h;
    img->len = need;
    img->used = 1;
    return id;
}

int32_t npl_ui_image_destroy(int32_t id)
{
    NplUiImage *img;
    if (id <= 0 || id >= NPL_UI_MAX_IMAGES || !g_images[id].used) return -1;
    img = &g_images[id];
    free(img->rgba);
    memset(img, 0, sizeof(*img));
    return 0;
}

int npl_ui_image_get(int32_t id, uint32_t *w, uint32_t *h,
                     const uint8_t **pixels, size_t *len)
{
    NplUiImage *img;
    if (id <= 0 || id >= NPL_UI_MAX_IMAGES || !g_images[id].used) return 0;
    img = &g_images[id];
    if (w) *w = img->w;
    if (h) *h = img->h;
    if (pixels) *pixels = img->rgba;
    if (len) *len = img->len;
    return 1;
}
