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
 */
typedef enum {
    NPL_UI_CMD_CLEAR = 1,
    NPL_UI_CMD_QUAD = 2,
    NPL_UI_CMD_GLYPH = 3,
    NPL_UI_CMD_PUSH_CLIP = 4,
    NPL_UI_CMD_POP_CLIP = 5,
    NPL_UI_CMD_IMAGE = 6
} NplUiDrawCmdOp;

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

/* Wire payload for CMD_IMAGE (48 bytes). */
typedef struct {
    float x, y, w, h;
    float u0, v0, u1, v1;
    uint32_t tint_rgba;
    uint32_t texture_id;
    uint32_t pad0;
    uint32_t pad1;
} NplUiImageWire;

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
int npl_ui_layout_solve(const uint8_t *in_nodes, size_t in_len,
                        float root_w, float root_h,
                        uint8_t *out_rects, size_t out_len);

/* Text shaping & glyph atlas (Phase 2). */
typedef struct {
    float width;
    float height;
    float ascent;
    float descent;
} NplUiTextMetrics;

int npl_ui_text_measure_utf8(const char *utf8, size_t len, float font_size,
                             int weight, float max_width, float scale,
                             NplUiTextMetrics *out_metrics);
int npl_ui_text_shape_utf8(const char *utf8, size_t len, float font_size,
                           int weight, float max_width, float scale,
                           int wrap_mode, uint8_t *out_glyphs, size_t out_cap,
                           uint32_t *out_count);
void npl_ui_text_frame_begin(void);
void npl_ui_text_frame_end(void);
int npl_ui_text_sync_atlas(NplUiGpuContext *gpu,
                           const NplUiGpuBackend *backend);

#endif /* NPL_UI_INTERNAL_H */
