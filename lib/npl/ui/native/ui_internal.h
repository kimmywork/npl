#ifndef NPL_UI_INTERNAL_H
#define NPL_UI_INTERNAL_H

#include <stddef.h>
#include <stdint.h>

/*
 * L0 Native Shell & GPU Kernel internal ABI.
 *
 * All native resources cross into Scheme exclusively as generation-tagged
 * 52-bit positive fixnum handles (no raw pointers or NPL heap pointers in C).
 */

#define NPL_UI_EVENT_QUEUE_CAP 1024
#define NPL_UI_MAX_WINDOWS 64
#define NPL_UI_MAX_TEXTURES 256
#define NPL_UI_MAX_FONTS 64

/* Generation-tagged handle packing (fits safely in 61-bit signed fixnum). */
#define NPL_UI_HANDLE_IDX(h) ((int)((uint64_t)(h) & 0xFFFFFu))
#define NPL_UI_HANDLE_GEN(h) ((uint64_t)(h) >> 20)
#define NPL_UI_MAKE_HANDLE(gen, idx) \
    ((int64_t)(((uint64_t)(gen) << 20) | ((uint64_t)(idx) & 0xFFFFFu)))

/* Event types written into flat caller-owned bytevectors (32 bytes/event). */
typedef enum {
    NPL_UI_EVT_NONE = 0,
    NPL_UI_EVT_CLOSE = 1,
    NPL_UI_EVT_RESIZE = 2,       /* a=width, b=height, f0=scale */
    NPL_UI_EVT_MOUSE_MOVE = 3,   /* f0=x, f1=y, mods */
    NPL_UI_EVT_MOUSE_DOWN = 4,   /* a=button, f0=x, f1=y, mods */
    NPL_UI_EVT_MOUSE_UP = 5,     /* a=button, f0=x, f1=y, mods */
    NPL_UI_EVT_MOUSE_WHEEL = 6,  /* f0=dx, f1=dy, mods */
    NPL_UI_EVT_KEY_DOWN = 7,     /* a=keycode, b=scancode, mods */
    NPL_UI_EVT_KEY_UP = 8,       /* a=keycode, b=scancode, mods */
    NPL_UI_EVT_CHAR = 9,         /* a=unicode codepoint, mods */
    NPL_UI_EVT_IME_START = 10,
    NPL_UI_EVT_IME_PREEDIT = 11, /* a=cursor_pos, b=utf8_len (in text buf) */
    NPL_UI_EVT_IME_COMMIT = 12,  /* a=utf8_len (in text buf) */
    NPL_UI_EVT_IME_END = 13,
    NPL_UI_EVT_FOCUS = 14,       /* a=1 focused, 0 unfocused */
    NPL_UI_EVT_WAKE = 15
} NplUiEventType;

/* Modifier bitflags */
#define NPL_UI_MOD_SHIFT 1u
#define NPL_UI_MOD_CTRL  2u
#define NPL_UI_MOD_ALT   4u
#define NPL_UI_MOD_SUPER 8u

/* Portable virtual key codes for common navigation/editing keys */
typedef enum {
    NPL_UI_KEY_UNKNOWN = 0,
    NPL_UI_KEY_BACKSPACE = 8,
    NPL_UI_KEY_TAB = 9,
    NPL_UI_KEY_ENTER = 13,
    NPL_UI_KEY_ESCAPE = 27,
    NPL_UI_KEY_SPACE = 32,
    NPL_UI_KEY_DELETE = 127,
    NPL_UI_KEY_LEFT = 256,
    NPL_UI_KEY_RIGHT = 257,
    NPL_UI_KEY_UP = 258,
    NPL_UI_KEY_DOWN = 259,
    NPL_UI_KEY_HOME = 260,
    NPL_UI_KEY_END = 261,
    NPL_UI_KEY_PAGE_UP = 262,
    NPL_UI_KEY_PAGE_DOWN = 263
} NplUiKeyCode;

/* Wire-format event record: 32 bytes, little-endian. */
typedef struct {
    uint32_t type;
    uint32_t mods;
    int32_t a;
    int32_t b;
    float f0;
    float f1;
    uint32_t text_offset;
    uint32_t text_len;
} NplUiEvent;

/*
 * Flat DrawCmd binary wire format (little-endian, backend-independent):
 *
 * Each command begins with a 4-byte uint32_t opcode, followed by fixed payload:
 *   CMD_CLEAR     (1): [r, g, b, a] (4 x f32 = 16 bytes)
 *   CMD_QUAD      (2): NplUiQuadCmd (80 bytes)
 *   CMD_GLYPH     (3): NplUiGlyphCmd (48 bytes)
 *   CMD_PUSH_CLIP (4): [x, y, w, h] (4 x f32 = 16 bytes)
 *   CMD_POP_CLIP  (5): (0 bytes)
 *   CMD_IMAGE     (6): NplUiImageCmd (48 bytes)
 *   CMD_PATH      (8): [vertex_count: u32] + vertex_count * NplUiPathVertex
 *   CMD_GLASS     (9): NplUiGlassWire (56 bytes)
 *   CMD_MATERIAL (10): NplUiMaterialWire (84 bytes)
 */
typedef enum {
    NPL_UI_CMD_CLEAR = 1,
    NPL_UI_CMD_QUAD = 2,
    NPL_UI_CMD_GLYPH = 3,
    NPL_UI_CMD_PUSH_CLIP = 4,
    NPL_UI_CMD_POP_CLIP = 5,
    NPL_UI_CMD_IMAGE = 6,
    NPL_UI_CMD_PATH = 8,
    NPL_UI_CMD_GLASS = 9,
    NPL_UI_CMD_MATERIAL = 10
} NplUiDrawCmdOp;

/* CPU-tessellated path vertex (16 bytes).  `coverage` is the antialiasing
 * ramp: 1 inside the shape, 0 outside the 1px feather band. */
typedef struct {
    float x, y;
    float coverage;
    uint32_t rgba;
} NplUiPathVertex;

/* Path command opcodes used by npl_ui_path_build(). */
enum {
    NPL_UI_PATH_MOVE = 0,
    NPL_UI_PATH_LINE = 1,
    NPL_UI_PATH_QUAD = 2,
    NPL_UI_PATH_CUBIC = 3,
    NPL_UI_PATH_CLOSE = 4,
    NPL_UI_PATH_ARC = 5
};

int npl_ui_path_build(const uint8_t *cmds, size_t len,
                      uint32_t color, float stroke_width, int fill,
                      uint8_t *out, size_t out_cap, uint32_t *out_count);

/* Tessellate a Lucide icon into path vertices scaled to the given box.
 * `stroke` is in the icon's 24-unit space (2.0 is the Lucide default). */
int npl_ui_icon_build(int32_t icon_id, float x, float y, float w, float h,
                      uint32_t color, float stroke, uint8_t *out,
                      size_t out_cap, uint32_t *out_count);

/* Dynamic WGSL material registry (validation device is created lazily). */
uint32_t npl_ui_material_compile(const char *src, uint32_t len,
                                 char *diag, size_t diag_cap);
int npl_ui_material_reload(uint32_t id, const char *src, uint32_t len,
                           char *diag, size_t diag_cap);
int npl_ui_material_destroy(uint32_t id);

/* 80-byte instanced SDF quad payload (matches WGSL storage/vertex struct). */
typedef struct {
    float x, y, w, h;
    float r0, r1, r2, r3;       /* top-left, top-right, bottom-right, bottom-left */
    uint32_t fill_rgba;         /* 0xRRGGBBAA */
    uint32_t fill_rgba2;        /* gradient end color (0 == solid fill_rgba) */
    uint32_t border_rgba;       /* 0xRRGGBBAA */
    uint32_t shadow_rgba;       /* 0xRRGGBBAA */
    float border_width;
    float shadow_blur;
    float shadow_ox;
    float shadow_oy;
    float clip_x, clip_y, clip_w, clip_h; /* filled by GPU encoder from clip stack */
    uint32_t corner;            /* 0 = circular arc, 1 = continuous/squircle */
    uint32_t pad0, pad1, pad2;
} NplUiQuadInstance;

/* Wire payload for CMD_QUAD (64 bytes; clip rect comes from clip stack). */
typedef struct {
    float x, y, w, h;
    float r0, r1, r2, r3;
    uint32_t fill_rgba;
    uint32_t fill_rgba2;
    uint32_t border_rgba;
    uint32_t shadow_rgba;
    float border_width;
    float shadow_blur;
    float shadow_ox;
    float shadow_oy;
    uint32_t corner;            /* 0 = circular arc, 1 = continuous/squircle */
} NplUiQuadWire;

/* Wire payload for CMD_GLYPH (48 bytes). */
typedef struct {
    float x, y, w, h;
    float u0, v0, u1, v1;
    uint32_t color_rgba;
    uint32_t is_color;          /* 0 = alpha mask (R8), 1 = RGBA color emoji */
    uint32_t pad0;
    uint32_t pad1;
} NplUiGlyphWire;

/* Wire payload for CMD_GLASS (56 bytes; clip rect comes from clip stack). */
typedef struct {
    float x, y, w, h;
    float r0, r1, r2, r3;
    uint32_t tint_rgba;
    uint32_t rim_rgba;
    float edge_width;   /* rim/refraction band width in logical px */
    float strength;     /* 0..1 refraction strength */
    float dispersion;   /* 0..1 chromatic dispersion */
    uint32_t corner;    /* 0 = circular arc, 1 = continuous/squircle */
} NplUiGlassWire;

/* Wire payload for CMD_MATERIAL (84 bytes; clip rect comes from clip stack). */
typedef struct {
    float x, y, w, h;
    int32_t material_id;
    float params[16];       /* p0..p3, 4 x vec4<f32> */
} NplUiMaterialWire;

/* Wire payload for CMD_IMAGE (48 bytes). */
typedef struct {
    float x, y, w, h;
    float u0, v0, u1, v1;
    uint32_t tint_rgba;
    uint32_t texture_id;
    uint32_t pad0;
    uint32_t pad1;
} NplUiImageWire;

/* Persistent raw-RGBA images for CMD_IMAGE.  Pixels are tightly packed
 * 8-bit RGBA; PNG/JPEG decoding is intentionally outside this layer. */
int32_t npl_ui_image_create(uint32_t w, uint32_t h, const uint8_t *rgba,
                            size_t len);
int32_t npl_ui_image_destroy(int32_t id);
int npl_ui_image_get(int32_t id, uint32_t *w, uint32_t *h,
                     const uint8_t **pixels, size_t *len);

/* Native window surface descriptor passed to GPU backend. */
typedef enum {
    NPL_UI_SURFACE_NONE = 0,
    NPL_UI_SURFACE_WIN32 = 1,
    NPL_UI_SURFACE_XLIB = 2,
    NPL_UI_SURFACE_WAYLAND = 3,
    NPL_UI_SURFACE_METAL = 4
} NplUiSurfaceKind;

typedef struct {
    NplUiSurfaceKind kind;
    void *ptr1;      /* HWND / Display* / wl_display* / CAMetalLayer* */
    void *ptr2;      /* HINSTANCE / NULL / wl_surface* / NULL */
    uint64_t id;     /* X11 Window id */
} NplUiNativeSurface;

/* GPU Backend abstraction — replaceable with native Metal/Vulkan/DX12 later. */
typedef struct NplUiGpuContext NplUiGpuContext;

typedef struct {
    const char *name;
    NplUiGpuContext *(*create_surface_ctx)(const NplUiNativeSurface *surface,
                                           uint32_t width, uint32_t height);
    NplUiGpuContext *(*create_headless_ctx)(uint32_t width, uint32_t height);
    void (*destroy_ctx)(NplUiGpuContext *ctx);
    int (*resize)(NplUiGpuContext *ctx, uint32_t width, uint32_t height);
    int (*upload_atlas)(NplUiGpuContext *ctx, const uint8_t *rgba_pixels,
                        uint32_t width, uint32_t height);
    int (*submit_frame)(NplUiGpuContext *ctx, const uint8_t *cmd_bytes,
                        size_t cmd_len, float logical_w, float logical_h,
                        float scale);
    int (*readback_rgba)(NplUiGpuContext *ctx, uint8_t *out_rgba,
                         size_t out_len);
} NplUiGpuBackend;

const NplUiGpuBackend *npl_ui_gpu_wgpu_backend(void);

/* Thread-safe event ring buffer + UTF-8 text arena for IME/char events. */
#define NPL_UI_TEXT_RING_CAP 8192

typedef struct {
    NplUiEvent events[NPL_UI_EVENT_QUEUE_CAP];
    uint32_t head;
    uint32_t tail;
    uint32_t count;
    char text_buf[NPL_UI_TEXT_RING_CAP];
    uint32_t text_head;
    void *lock; /* pthread_mutex_t* */
} NplUiEventQueue;

int npl_ui_eq_init(NplUiEventQueue *q);
void npl_ui_eq_destroy(NplUiEventQueue *q);
void npl_ui_eq_push(NplUiEventQueue *q, const NplUiEvent *ev,
                    const char *utf8_text, uint32_t text_len);
uint32_t npl_ui_eq_drain(NplUiEventQueue *q, NplUiEvent *out_events,
                         uint32_t max_events, char *out_text,
                         uint32_t max_text, uint32_t *out_text_len);

/* Platform window object (implemented per-OS). */
typedef struct NplUiPlatformWindow NplUiPlatformWindow;

/* Native cursor ids shared by the platform backends. */
enum {
    NPL_UI_CURSOR_DEFAULT = 0,
    NPL_UI_CURSOR_POINTER = 1,
    NPL_UI_CURSOR_TEXT = 2,
    NPL_UI_CURSOR_EW_RESIZE = 3,
    NPL_UI_CURSOR_NS_RESIZE = 4,
    NPL_UI_CURSOR_CROSSHAIR = 5
};

NplUiPlatformWindow *npl_ui_platform_create_window(
    const char *title, int width, int height, NplUiEventQueue *eq,
    NplUiNativeSurface *out_surface);
void npl_ui_platform_destroy_window(NplUiPlatformWindow *win);
void npl_ui_platform_get_size(NplUiPlatformWindow *win, int *out_w, int *out_h,
                              float *out_scale);
void npl_ui_platform_poll_events(NplUiPlatformWindow *win);
void npl_ui_platform_wait_events(NplUiPlatformWindow *win, int timeout_ms);
void npl_ui_platform_wake(NplUiPlatformWindow *win);
/* mode: 0 = system, 1 = dark, 2 = light */
void npl_ui_platform_set_appearance(NplUiPlatformWindow *win, int mode);
void npl_ui_platform_set_cursor(NplUiPlatformWindow *win, int cursor);
typedef void (*NplUiLiveResizeFn)(void *userdata, int phys_w, int phys_h,
                                  float scale);
void npl_ui_platform_set_live_resize_cb(NplUiPlatformWindow *win,
                                        NplUiLiveResizeFn cb, void *userdata);
void npl_ui_platform_set_ime_rect(NplUiPlatformWindow *win, int x, int y,
                                  int w, int h);
/* Copy the native window title as UTF-8; returns bytes written or -1. */
int npl_ui_platform_get_title(NplUiPlatformWindow *win, char *out_utf8,
                              size_t cap);
int npl_ui_platform_clipboard_get(NplUiPlatformWindow *win, char *out_utf8,
                                  size_t cap);
int npl_ui_platform_clipboard_set(NplUiPlatformWindow *win, const char *utf8,
                                  size_t len);

/* Generation-tagged window/headless handle table. */
typedef struct {
    uint64_t gen;
    int idx;
    int active_ops;
    int closing;
    int is_headless;
    int width;
    int height;
    float scale;
    NplUiPlatformWindow *platform;
    NplUiGpuContext *gpu;
    const NplUiGpuBackend *backend;
    NplUiEventQueue eq;
} NplUiWindowSlot;

int64_t npl_ui_slot_alloc(NplUiWindowSlot **out_slot);
NplUiWindowSlot *npl_ui_slot_acquire(int64_t handle);
void npl_ui_slot_release(NplUiWindowSlot *slot);
int npl_ui_slot_close(int64_t handle);

/* Layout engine (Phase 2). */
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

int npl_ui_layout_solve(const uint8_t *in_nodes, size_t in_len,
                        float root_w, float root_h,
                        uint8_t *out_rects, size_t out_len);

/* C-owned retained scene: node pool, layout cache, hit-test and animation.
 * Nodes are keyed by the Scheme scene-node id; the pool never stores NPL
 * heap pointers. */
typedef struct {
    float radius;
    float border_w;
    float shadow_blur;
    uint32_t bg, bg2, border, shadow;
    float font_size;
    int32_t weight;
    uint32_t color;
    int32_t wrap;
    int32_t family;             /* 0 = sans, 1 = mono */
    float glass_strength;       /* 0 = no glass overlay */
    float glass_edge;
    float glass_dispersion;
    uint32_t glass_tint;
    uint32_t glass_rim;
    int32_t glass;
    int32_t corner_style;       /* -1 = use the scene default, 0/1 explicit */
} NplUiNodeStyle;

typedef struct {
    int used;
    int32_t kind;          /* 0=box, 1=text, 2=portal, 3=scroll, 4=other */
    int32_t clip;
    int32_t parent;
    int32_t *children;
    int32_t child_count;
    int32_t child_cap;
    NplUiLayoutNode spec;
    NplUiLayoutRect rect;
    NplUiNodeStyle style;
    char *text;
    int32_t text_len;
    int32_t text_cap;
    uint8_t *custom;
    int32_t custom_len;
    int32_t custom_cap;
    float scroll_x, scroll_y;
    float tx, ty, sx, sy, rot, opacity;
    /* Four spring channels: tx, ty, scale, opacity. */
    struct {
        int active;
        float pos;
        float vel;
        float target;
        float stiffness;
        float damping;
    } anim[4];
    /* Four oscillator channels; they take precedence over springs and keep
     * moving during native live resize (the live resize callback ticks them).
     */
    struct {
        int active;
        float base;
        float amp;
        float freq;
        float phase;
    } osc[4];
} NplUiSceneNode;

int npl_ui_scene_node_create(int32_t id, int32_t kind);
int npl_ui_scene_node_set_layout(int32_t id, const uint8_t *spec, size_t len);
int npl_ui_scene_node_set_meta(int32_t id, int32_t kind, int32_t clip,
                               float scroll_x, float scroll_y);
int npl_ui_scene_node_set_transform(int32_t id, float tx, float ty,
                                    float sx, float sy, float opacity);
int npl_ui_scene_node_set_style(int32_t id, const uint8_t *style, size_t len);
int npl_ui_scene_node_set_text(int32_t id, const char *text, size_t len);
int npl_ui_scene_node_set_custom_draw(int32_t id, const uint8_t *draw,
                                      size_t len);
int npl_ui_scene_paint(int32_t root, float r, float g, float b, float scale,
                       uint8_t *out, size_t cap);
void npl_ui_scene_bind_window(int64_t window, int32_t root);
void npl_ui_scene_live_resize_cb(void *userdata, int phys_w, int phys_h,
                                 float scale);
int npl_ui_scene_node_add_child(int32_t parent, int32_t child);
int npl_ui_scene_node_remove_child(int32_t parent, int32_t child);
int npl_ui_scene_node_set_children(int32_t parent, const int32_t *children,
                                   int32_t count);
void npl_ui_scene_node_destroy(int32_t id);
int npl_ui_scene_layout(int32_t root, float width, float height,
                        const int32_t *handles, int32_t count,
                        uint8_t *out_rects, size_t rects_len,
                        uint8_t *out_transforms, size_t transforms_len);
int npl_ui_scene_hit_test(int32_t root, float x, float y);
int npl_ui_scene_animate_spring(int32_t id, int32_t channel, float target,
                                float stiffness, float damping);
int npl_ui_scene_oscillate(int32_t id, int32_t channel, float base,
                           float amp, float freq, float phase);
int npl_ui_scene_oscillate_stop(int32_t id, int32_t channel);
int npl_ui_scene_animate_spring_vel(int32_t id, int32_t channel, float pos,
                                    float vel, float target, float stiffness,
                                    float damping);
void npl_ui_scene_set_corner_style(int32_t corner);
int npl_ui_scene_tick(float dt);
int npl_ui_scene_active_anims(void);
int npl_ui_text_measure_count(void);

/* Text shaping & glyph atlas (Phase 2). */
typedef struct {
    float width;
    float height;
    float ascent;
    float descent;
} NplUiTextMetrics;

int npl_ui_text_measure_uncached(const char *utf8, size_t len, float font_size,
                                 int weight, float max_width, float scale,
                                 int family, NplUiTextMetrics *out_metrics);
int npl_ui_text_measure_utf8(const char *utf8, size_t len, float font_size,
                             int weight, float max_width, float scale,
                             int family, NplUiTextMetrics *out_metrics);
int npl_ui_text_measure_count(void);
int npl_ui_text_missing_glyphs(const char *utf8, size_t len, int family);
int npl_ui_text_shape_utf8(const char *utf8, size_t len, float font_size,
                           int weight, float max_width, float scale,
                           int wrap_mode, int family, uint8_t *out_glyphs,
                           size_t out_cap, uint32_t *out_count);
void npl_ui_text_frame_begin(void);
void npl_ui_text_frame_end(void);
int npl_ui_text_sync_atlas(NplUiGpuContext *gpu,
                           const NplUiGpuBackend *backend);

#endif /* NPL_UI_INTERNAL_H */
