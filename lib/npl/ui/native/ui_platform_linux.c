/*
 * ui_platform_linux.c — Linux X11 (+ optional Wayland) native window, input,
 * XIM/UTF-8 IME, clipboard, and eventfd wakeup bridge for L0.
 */

#if defined(__linux__)

#define _POSIX_C_SOURCE 200809L

#include "ui_internal.h"

#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/cursorfont.h>
#include <X11/keysym.h>

#include <errno.h>
#include <poll.h>
#include <stdlib.h>
#include <string.h>
#include <sys/eventfd.h>
#include <unistd.h>

struct NplUiPlatformWindow {
    Display *dpy;
    Window xwin;
    Atom wm_delete;
    Atom atom_clipboard;
    Atom atom_utf8;
    Atom atom_targets;
    Atom atom_prop;
    XIM xim;
    XIC xic;
    int wake_fd;
    NplUiEventQueue *eq;
    int width;
    int height;
    float scale;
    char *clip_owned;
    size_t clip_owned_len;
    NplUiLiveResizeFn live_cb;
    void *live_userdata;
    Cursor cursors[6];
    int cursor_id;
};

static uint32_t x11_mods(unsigned int state)
{
    uint32_t m = 0;
    if (state & ShiftMask) m |= NPL_UI_MOD_SHIFT;
    if (state & ControlMask) m |= NPL_UI_MOD_CTRL;
    if (state & Mod1Mask) m |= NPL_UI_MOD_ALT;
    if (state & Mod4Mask) m |= NPL_UI_MOD_SUPER;
    return m;
}

static int32_t x11_translate_keysym(KeySym ks)
{
    switch (ks) {
        case XK_BackSpace: return NPL_UI_KEY_BACKSPACE;
        case XK_Tab: return NPL_UI_KEY_TAB;
        case XK_Return:
        case XK_KP_Enter: return NPL_UI_KEY_ENTER;
        case XK_Escape: return NPL_UI_KEY_ESCAPE;
        case XK_space: return NPL_UI_KEY_SPACE;
        case XK_Delete: return NPL_UI_KEY_DELETE;
        case XK_Left: return NPL_UI_KEY_LEFT;
        case XK_Right: return NPL_UI_KEY_RIGHT;
        case XK_Up: return NPL_UI_KEY_UP;
        case XK_Down: return NPL_UI_KEY_DOWN;
        case XK_Home: return NPL_UI_KEY_HOME;
        case XK_End: return NPL_UI_KEY_END;
        case XK_Page_Up: return NPL_UI_KEY_PAGE_UP;
        case XK_Page_Down: return NPL_UI_KEY_PAGE_DOWN;
        default:
            if (ks >= 'a' && ks <= 'z') return (int32_t)(ks - 'a' + 'A');
            if (ks < 128) return (int32_t)ks;
            return (int32_t)(ks & 0xFFFF);
    }
}

static uint32_t utf8_decode_one(const char *s, int len)
{
    unsigned char c0;
    if (len <= 0) return 0;
    c0 = (unsigned char)s[0];
    if (c0 < 0x80) return c0;
    if ((c0 & 0xE0) == 0xC0 && len >= 2) {
        return ((uint32_t)(c0 & 0x1F) << 6) | ((uint32_t)(s[1] & 0x3F));
    }
    if ((c0 & 0xF0) == 0xE0 && len >= 3) {
        return ((uint32_t)(c0 & 0x0F) << 12) |
               ((uint32_t)(s[1] & 0x3F) << 6) |
               ((uint32_t)(s[2] & 0x3F));
    }
    if ((c0 & 0xF8) == 0xF0 && len >= 4) {
        return ((uint32_t)(c0 & 0x07) << 18) |
               ((uint32_t)(s[1] & 0x3F) << 12) |
               ((uint32_t)(s[2] & 0x3F) << 6) |
               ((uint32_t)(s[3] & 0x3F));
    }
    return 0;
}

static void x11_handle_selection_request(NplUiPlatformWindow *win,
                                         XSelectionRequestEvent *req)
{
    XSelectionEvent resp;
    memset(&resp, 0, sizeof(resp));
    resp.type = SelectionNotify;
    resp.display = req->display;
    resp.requestor = req->requestor;
    resp.selection = req->selection;
    resp.target = req->target;
    resp.time = req->time;
    resp.property = None;

    if (req->target == win->atom_targets) {
        Atom targets[2];
        targets[0] = win->atom_targets;
        targets[1] = win->atom_utf8;
        XChangeProperty(win->dpy, req->requestor, req->property, XA_ATOM, 32,
                        PropModeReplace, (unsigned char *)targets, 2);
        resp.property = req->property;
    } else if (req->target == win->atom_utf8 || req->target == XA_STRING) {
        if (win->clip_owned) {
            XChangeProperty(win->dpy, req->requestor, req->property,
                            req->target, 8, PropModeReplace,
                            (unsigned char *)win->clip_owned,
                            (int)win->clip_owned_len);
            resp.property = req->property;
        }
    }
    XSendEvent(win->dpy, req->requestor, False, 0, (XEvent *)&resp);
    XFlush(win->dpy);
}

static void x11_dispatch_event(NplUiPlatformWindow *win, XEvent *xe)
{
    NplUiEvent ev;
    memset(&ev, 0, sizeof(ev));

    if (XFilterEvent(xe, None)) return;

    switch (xe->type) {
        case ClientMessage:
            if ((Atom)xe->xclient.data.l[0] == win->wm_delete) {
                ev.type = NPL_UI_EVT_CLOSE;
                npl_ui_eq_push(win->eq, &ev, NULL, 0);
            }
            break;

        case ConfigureNotify:
            if (xe->xconfigure.width != win->width ||
                xe->xconfigure.height != win->height) {
                win->width = xe->xconfigure.width;
                win->height = xe->xconfigure.height;
                ev.type = NPL_UI_EVT_RESIZE;
                ev.a = win->width;
                ev.b = win->height;
                ev.f0 = win->scale;
                npl_ui_eq_push(win->eq, &ev, NULL, 0);
                if (win->live_cb) {
                    win->live_cb(win->live_userdata, win->width,
                                 win->height, win->scale);
                }
            }
            break;

        case MotionNotify:
            ev.type = NPL_UI_EVT_MOUSE_MOVE;
            ev.mods = x11_mods(xe->xmotion.state);
            ev.f0 = (float)xe->xmotion.x / win->scale;
            ev.f1 = (float)xe->xmotion.y / win->scale;
            npl_ui_eq_push(win->eq, &ev, NULL, 0);
            break;

        case ButtonPress:
            if (xe->xbutton.button == 4 || xe->xbutton.button == 5 ||
                xe->xbutton.button == 6 || xe->xbutton.button == 7) {
                ev.type = NPL_UI_EVT_MOUSE_WHEEL;
                ev.mods = x11_mods(xe->xbutton.state);
                if (xe->xbutton.button == 4) ev.f1 = 40.0f;
                if (xe->xbutton.button == 5) ev.f1 = -40.0f;
                if (xe->xbutton.button == 6) ev.f0 = 40.0f;
                if (xe->xbutton.button == 7) ev.f0 = -40.0f;
                npl_ui_eq_push(win->eq, &ev, NULL, 0);
            } else {
                ev.type = NPL_UI_EVT_MOUSE_DOWN;
                ev.a = (xe->xbutton.button == 1) ? 0 : (xe->xbutton.button == 3 ? 1 : 2);
                ev.mods = x11_mods(xe->xbutton.state);
                ev.f0 = (float)xe->xbutton.x / win->scale;
                ev.f1 = (float)xe->xbutton.y / win->scale;
                npl_ui_eq_push(win->eq, &ev, NULL, 0);
            }
            break;

        case ButtonRelease:
            if (xe->xbutton.button <= 3) {
                ev.type = NPL_UI_EVT_MOUSE_UP;
                ev.a = (xe->xbutton.button == 1) ? 0 : (xe->xbutton.button == 3 ? 1 : 2);
                ev.mods = x11_mods(xe->xbutton.state);
                ev.f0 = (float)xe->xbutton.x / win->scale;
                ev.f1 = (float)xe->xbutton.y / win->scale;
                npl_ui_eq_push(win->eq, &ev, NULL, 0);
            }
            break;

        case KeyPress: {
            char buf[64];
            KeySym ks = NoSymbol;
            Status st = 0;
            int n = 0;
            if (win->xic) {
                n = Xutf8LookupString(win->xic, &xe->xkey, buf, sizeof(buf) - 1, &ks, &st);
            } else {
                n = XLookupString(&xe->xkey, buf, sizeof(buf) - 1, &ks, NULL);
            }
            ev.type = NPL_UI_EVT_KEY_DOWN;
            ev.a = x11_translate_keysym(ks);
            ev.b = (int32_t)xe->xkey.keycode;
            ev.mods = x11_mods(xe->xkey.state);
            npl_ui_eq_push(win->eq, &ev, NULL, 0);

            if (n > 0) {
                buf[n] = '\0';
                if (n > 1 || ((unsigned char)buf[0] >= 32 && (unsigned char)buf[0] != 127)) {
                    uint32_t cp = utf8_decode_one(buf, n);
                    if (n > 4 || (cp == 0)) {
                        NplUiEvent cev;
                        memset(&cev, 0, sizeof(cev));
                        cev.type = NPL_UI_EVT_IME_COMMIT;
                        cev.a = n;
                        npl_ui_eq_push(win->eq, &cev, buf, (uint32_t)n);
                    } else if (cp >= 32 && cp != 127) {
                        NplUiEvent cev;
                        memset(&cev, 0, sizeof(cev));
                        cev.type = NPL_UI_EVT_CHAR;
                        cev.a = (int32_t)cp;
                        cev.mods = x11_mods(xe->xkey.state);
                        npl_ui_eq_push(win->eq, &cev, NULL, 0);
                    }
                }
            }
            break;
        }

        case KeyRelease: {
            KeySym ks = XLookupKeysym(&xe->xkey, 0);
            ev.type = NPL_UI_EVT_KEY_UP;
            ev.a = x11_translate_keysym(ks);
            ev.b = (int32_t)xe->xkey.keycode;
            ev.mods = x11_mods(xe->xkey.state);
            npl_ui_eq_push(win->eq, &ev, NULL, 0);
            break;
        }

        case FocusIn:
        case FocusOut:
            ev.type = NPL_UI_EVT_FOCUS;
            ev.a = (xe->type == FocusIn) ? 1 : 0;
            npl_ui_eq_push(win->eq, &ev, NULL, 0);
            break;

        case SelectionRequest:
            x11_handle_selection_request(win, &xe->xselectionrequest);
            break;

        default:
            break;
    }
}

NplUiPlatformWindow *npl_ui_platform_create_window(
    const char *title, int width, int height, NplUiEventQueue *eq,
    NplUiNativeSurface *out_surface)
{
    NplUiPlatformWindow *win;
    int screen;
    Window root;

    win = (NplUiPlatformWindow *)calloc(1, sizeof(*win));
    if (!win) return NULL;
    win->eq = eq;
    win->width = width > 0 ? width : 800;
    win->height = height > 0 ? height : 600;
    win->scale = 1.0f;
    win->wake_fd = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);

    win->dpy = XOpenDisplay(NULL);
    if (!win->dpy) {
        if (win->wake_fd >= 0) close(win->wake_fd);
        free(win);
        return NULL;
    }

    screen = DefaultScreen(win->dpy);
    root = RootWindow(win->dpy, screen);
    win->xwin = XCreateSimpleWindow(
        win->dpy, root, 0, 0, (unsigned int)win->width, (unsigned int)win->height,
        0, BlackPixel(win->dpy, screen), BlackPixel(win->dpy, screen));

    XSelectInput(win->dpy, win->xwin,
                 ExposureMask | StructureNotifyMask | KeyPressMask |
                 KeyReleaseMask | ButtonPressMask | ButtonReleaseMask |
                 PointerMotionMask | FocusChangeMask);

    win->wm_delete = XInternAtom(win->dpy, "WM_DELETE_WINDOW", False);
    XSetWMProtocols(win->dpy, win->xwin, &win->wm_delete, 1);
    win->atom_clipboard = XInternAtom(win->dpy, "CLIPBOARD", False);
    win->atom_utf8 = XInternAtom(win->dpy, "UTF8_STRING", False);
    win->atom_targets = XInternAtom(win->dpy, "TARGETS", False);
    win->atom_prop = XInternAtom(win->dpy, "NPL_UI_CLIP", False);

    XStoreName(win->dpy, win->xwin, title ? title : "NPL UI");

    win->xim = XOpenIM(win->dpy, NULL, NULL, NULL);
    if (win->xim) {
        win->xic = XCreateIC(win->xim,
                             XNInputStyle, XIMPreeditNothing | XIMStatusNothing,
                             XNClientWindow, win->xwin,
                             XNFocusWindow, win->xwin,
                             NULL);
    }

    XMapWindow(win->dpy, win->xwin);
    XFlush(win->dpy);

    if (out_surface) {
        out_surface->kind = NPL_UI_SURFACE_XLIB;
        out_surface->ptr1 = win->dpy;
        out_surface->ptr2 = NULL;
        out_surface->id = (uint64_t)win->xwin;
    }
    return win;
}

void npl_ui_platform_destroy_window(NplUiPlatformWindow *win)
{
    if (!win) return;
    free(win->clip_owned);
    if (win->dpy) {
        int ci;
        for (ci = 0; ci < 6; ci++) {
            if (win->cursors[ci]) XFreeCursor(win->dpy, win->cursors[ci]);
        }
    }
    if (win->xic) XDestroyIC(win->xic);
    if (win->xim) XCloseIM(win->xim);
    if (win->dpy) {
        if (win->xwin) XDestroyWindow(win->dpy, win->xwin);
        XCloseDisplay(win->dpy);
    }
    if (win->wake_fd >= 0) close(win->wake_fd);
    free(win);
}

void npl_ui_platform_get_size(NplUiPlatformWindow *win, int *out_w, int *out_h,
                              float *out_scale)
{
    if (!win) return;
    if (out_w) *out_w = win->width;
    if (out_h) *out_h = win->height;
    if (out_scale) *out_scale = win->scale;
}

void npl_ui_platform_poll_events(NplUiPlatformWindow *win)
{
    if (!win || !win->dpy) return;
    if (win->wake_fd >= 0) {
        uint64_t val = 0;
        if (read(win->wake_fd, &val, sizeof(val)) > 0) {
            NplUiEvent ev;
            memset(&ev, 0, sizeof(ev));
            ev.type = NPL_UI_EVT_WAKE;
            npl_ui_eq_push(win->eq, &ev, NULL, 0);
        }
    }
    while (XPending(win->dpy) > 0) {
        XEvent xe;
        XNextEvent(win->dpy, &xe);
        x11_dispatch_event(win, &xe);
    }
}

void npl_ui_platform_wait_events(NplUiPlatformWindow *win, int timeout_ms)
{
    struct pollfd fds[2];
    int nfds = 0;
    if (!win || !win->dpy) return;
    if (XPending(win->dpy) > 0) {
        npl_ui_platform_poll_events(win);
        return;
    }
    fds[nfds].fd = ConnectionNumber(win->dpy);
    fds[nfds].events = POLLIN;
    fds[nfds].revents = 0;
    nfds++;
    if (win->wake_fd >= 0) {
        fds[nfds].fd = win->wake_fd;
        fds[nfds].events = POLLIN;
        fds[nfds].revents = 0;
        nfds++;
    }
    (void)poll(fds, (nfds_t)nfds, timeout_ms);
    npl_ui_platform_poll_events(win);
}

void npl_ui_platform_wake(NplUiPlatformWindow *win)
{
    if (win && win->wake_fd >= 0) {
        uint64_t one = 1;
        ssize_t r = write(win->wake_fd, &one, sizeof(one));
        (void)r;
    }
}

void npl_ui_platform_set_live_resize_cb(NplUiPlatformWindow *win,
                                        NplUiLiveResizeFn cb, void *userdata)
{
    if (!win) return;
    win->live_cb = cb;
    win->live_userdata = userdata;
}

void npl_ui_platform_set_cursor(NplUiPlatformWindow *win, int cursor)
{
    unsigned int shape;
    Cursor c;
    if (!win || !win->dpy || !win->xwin) return;
    if (cursor < 0 || cursor > 5) cursor = NPL_UI_CURSOR_DEFAULT;
    if (cursor == win->cursor_id) return;
    switch (cursor) {
        case NPL_UI_CURSOR_POINTER: shape = XC_hand2; break;
        case NPL_UI_CURSOR_TEXT: shape = XC_xterm; break;
        case NPL_UI_CURSOR_EW_RESIZE: shape = XC_sb_h_double_arrow; break;
        case NPL_UI_CURSOR_NS_RESIZE: shape = XC_sb_v_double_arrow; break;
        case NPL_UI_CURSOR_CROSSHAIR: shape = XC_crosshair; break;
        default: shape = XC_left_ptr; break;
    }
    c = win->cursors[cursor];
    if (!c) {
        c = XCreateFontCursor(win->dpy, shape);
        win->cursors[cursor] = c;
    }
    if (c) {
        XDefineCursor(win->dpy, win->xwin, c);
        XFlush(win->dpy);
        win->cursor_id = cursor;
    }
}

void npl_ui_platform_set_appearance(NplUiPlatformWindow *win, int mode)
{
    (void)win; (void)mode;
}

void npl_ui_platform_set_ime_rect(NplUiPlatformWindow *win, int x, int y,
                                  int w, int h)
{
    (void)win; (void)x; (void)y; (void)w; (void)h;
}

int npl_ui_platform_get_title(NplUiPlatformWindow *win, char *out_utf8,
                              size_t cap)
{
    char *name = NULL;
    size_t n;
    if (!win || !win->dpy || !win->xwin || !out_utf8 || cap == 0) return -1;
    if (!XFetchName(win->dpy, win->xwin, &name) || !name) return -1;
    n = strlen(name);
    if (n >= cap) n = cap - 1;
    memcpy(out_utf8, name, n);
    out_utf8[n] = '\0';
    XFree(name);
    return (int)n;
}

int npl_ui_platform_clipboard_get(NplUiPlatformWindow *win, char *out_utf8,
                                  size_t cap)
{
    if (!win || !win->dpy || !out_utf8 || cap == 0) return -1;
    if (XGetSelectionOwner(win->dpy, win->atom_clipboard) == win->xwin &&
        win->clip_owned) {
        size_t n = win->clip_owned_len < cap ? win->clip_owned_len : cap;
        memcpy(out_utf8, win->clip_owned, n);
        return (int)n;
    }
    return 0;
}

int npl_ui_platform_clipboard_set(NplUiPlatformWindow *win, const char *utf8,
                                  size_t len)
{
    char *copy;
    if (!win || !win->dpy || !utf8) return -1;
    copy = (char *)malloc(len + 1);
    if (!copy) return -1;
    memcpy(copy, utf8, len);
    copy[len] = '\0';
    free(win->clip_owned);
    win->clip_owned = copy;
    win->clip_owned_len = len;
    XSetSelectionOwner(win->dpy, win->atom_clipboard, win->xwin, CurrentTime);
    XFlush(win->dpy);
    return 0;
}

#endif /* __linux__ */
