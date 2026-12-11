/*
 * ui_platform_win32.c — Win32 native window, input, IMM32 IME, clipboard,
 * HiDPI, and wakeup bridge for L0.
 */

#ifdef _WIN32

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <windowsx.h>
#include <imm.h>

#include "ui_internal.h"

#include <stdlib.h>
#include <string.h>

#define NPL_UI_WM_WAKE (WM_APP + 1)
#define NPL_UI_WIN_CLASS L"NplUiWindowClass"

struct NplUiPlatformWindow {
    HWND hwnd;
    HINSTANCE hinstance;
    NplUiEventQueue *eq;
    int width;
    int height;
    float scale;
    uint16_t high_surrogate;
    HCURSOR cursor;
    NplUiLiveResizeFn live_cb;
    void *live_userdata;
};

static uint32_t win32_mods(void)
{
    uint32_t m = 0;
    if (GetKeyState(VK_SHIFT) & 0x8000) m |= NPL_UI_MOD_SHIFT;
    if (GetKeyState(VK_CONTROL) & 0x8000) m |= NPL_UI_MOD_CTRL;
    if (GetKeyState(VK_MENU) & 0x8000) m |= NPL_UI_MOD_ALT;
    if ((GetKeyState(VK_LWIN) & 0x8000) || (GetKeyState(VK_RWIN) & 0x8000)) {
        m |= NPL_UI_MOD_SUPER;
    }
    return m;
}

static int32_t win32_translate_vk(WPARAM vk)
{
    switch (vk) {
        case VK_BACK: return NPL_UI_KEY_BACKSPACE;
        case VK_TAB: return NPL_UI_KEY_TAB;
        case VK_RETURN: return NPL_UI_KEY_ENTER;
        case VK_ESCAPE: return NPL_UI_KEY_ESCAPE;
        case VK_SPACE: return NPL_UI_KEY_SPACE;
        case VK_DELETE: return NPL_UI_KEY_DELETE;
        case VK_LEFT: return NPL_UI_KEY_LEFT;
        case VK_RIGHT: return NPL_UI_KEY_RIGHT;
        case VK_UP: return NPL_UI_KEY_UP;
        case VK_DOWN: return NPL_UI_KEY_DOWN;
        case VK_HOME: return NPL_UI_KEY_HOME;
        case VK_END: return NPL_UI_KEY_END;
        case VK_PRIOR: return NPL_UI_KEY_PAGE_UP;
        case VK_NEXT: return NPL_UI_KEY_PAGE_DOWN;
        default: return (int32_t)vk;
    }
}

static float win32_dpi_scale(HWND hwnd)
{
    typedef UINT (WINAPI *GetDpiForWindowFn)(HWND);
    HMODULE user32 = GetModuleHandleW(L"user32.dll");
    if (user32) {
        GetDpiForWindowFn fn = (GetDpiForWindowFn)GetProcAddress(user32, "GetDpiForWindow");
        if (fn) {
            UINT dpi = fn(hwnd);
            if (dpi > 0) return (float)dpi / 96.0f;
        }
    }
    return 1.0f;
}

static void win32_enable_hidpi(void)
{
    typedef BOOL (WINAPI *SetAwarenessFn)(HANDLE);
    HMODULE user32 = GetModuleHandleW(L"user32.dll");
    if (user32) {
        SetAwarenessFn fn = (SetAwarenessFn)GetProcAddress(
            user32, "SetProcessDpiAwarenessContext");
        if (fn) {
            /* DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = (HANDLE)-4 */
            fn((HANDLE)(intptr_t)-4);
            return;
        }
    }
    SetProcessDPIAware();
}

static void win32_push_ime_str(NplUiPlatformWindow *win, HIMC himc,
                               DWORD index, uint32_t ev_type)
{
    LONG bytes = ImmGetCompositionStringW(himc, index, NULL, 0);
    if (bytes <= 0) return;
    {
        wchar_t *wbuf = (wchar_t *)malloc((size_t)bytes + 2);
        int utf8_len;
        char *utf8;
        if (!wbuf) return;
        ImmGetCompositionStringW(himc, index, wbuf, (DWORD)bytes);
        wbuf[bytes / 2] = 0;
        utf8_len = WideCharToMultiByte(CP_UTF8, 0, wbuf, (int)(bytes / 2),
                                       NULL, 0, NULL, NULL);
        if (utf8_len > 0) {
            utf8 = (char *)malloc((size_t)utf8_len);
            if (utf8) {
                NplUiEvent ev;
                memset(&ev, 0, sizeof(ev));
                WideCharToMultiByte(CP_UTF8, 0, wbuf, (int)(bytes / 2),
                                    utf8, utf8_len, NULL, NULL);
                ev.type = ev_type;
                ev.a = (int32_t)utf8_len;
                if (ev_type == NPL_UI_EVT_IME_PREEDIT) {
                    ev.b = (int32_t)ImmGetCompositionStringW(himc, GCS_CURSORPOS, NULL, 0);
                }
                npl_ui_eq_push(win->eq, &ev, utf8, (uint32_t)utf8_len);
                free(utf8);
            }
        }
        free(wbuf);
    }
}

static LRESULT CALLBACK win32_wndproc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp)
{
    NplUiPlatformWindow *win = (NplUiPlatformWindow *)GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    NplUiEvent ev;

    if (!win || !win->eq) {
        return DefWindowProcW(hwnd, msg, wp, lp);
    }

    memset(&ev, 0, sizeof(ev));
    switch (msg) {
        case WM_CLOSE:
            ev.type = NPL_UI_EVT_CLOSE;
            npl_ui_eq_push(win->eq, &ev, NULL, 0);
            return 0;

        case WM_SIZE:
            win->width = LOWORD(lp);
            win->height = HIWORD(lp);
            win->scale = win32_dpi_scale(hwnd);
            ev.type = NPL_UI_EVT_RESIZE;
            ev.a = win->width;
            ev.b = win->height;
            ev.f0 = win->scale;
            npl_ui_eq_push(win->eq, &ev, NULL, 0);
            if (win->live_cb) {
                win->live_cb(win->live_userdata, win->width, win->height,
                             win->scale);
            }
            return 0;

        case WM_MOUSEMOVE:
            ev.type = NPL_UI_EVT_MOUSE_MOVE;
            ev.mods = win32_mods();
            ev.f0 = (float)GET_X_LPARAM(lp) / win->scale;
            ev.f1 = (float)GET_Y_LPARAM(lp) / win->scale;
            npl_ui_eq_push(win->eq, &ev, NULL, 0);
            return 0;

        case WM_LBUTTONDOWN:
        case WM_RBUTTONDOWN:
        case WM_MBUTTONDOWN:
            SetCapture(hwnd);
            ev.type = NPL_UI_EVT_MOUSE_DOWN;
            ev.a = (msg == WM_LBUTTONDOWN) ? 0 : (msg == WM_RBUTTONDOWN ? 1 : 2);
            ev.mods = win32_mods();
            ev.f0 = (float)GET_X_LPARAM(lp) / win->scale;
            ev.f1 = (float)GET_Y_LPARAM(lp) / win->scale;
            npl_ui_eq_push(win->eq, &ev, NULL, 0);
            return 0;

        case WM_LBUTTONUP:
        case WM_RBUTTONUP:
        case WM_MBUTTONUP:
            ReleaseCapture();
            ev.type = NPL_UI_EVT_MOUSE_UP;
            ev.a = (msg == WM_LBUTTONUP) ? 0 : (msg == WM_RBUTTONUP ? 1 : 2);
            ev.mods = win32_mods();
            ev.f0 = (float)GET_X_LPARAM(lp) / win->scale;
            ev.f1 = (float)GET_Y_LPARAM(lp) / win->scale;
            npl_ui_eq_push(win->eq, &ev, NULL, 0);
            return 0;

        case WM_MOUSEWHEEL:
            ev.type = NPL_UI_EVT_MOUSE_WHEEL;
            ev.mods = win32_mods();
            ev.f1 = (float)GET_WHEEL_DELTA_WPARAM(wp) / (float)WHEEL_DELTA * 40.0f;
            npl_ui_eq_push(win->eq, &ev, NULL, 0);
            return 0;

        case WM_MOUSEHWHEEL:
            ev.type = NPL_UI_EVT_MOUSE_WHEEL;
            ev.mods = win32_mods();
            ev.f0 = (float)GET_WHEEL_DELTA_WPARAM(wp) / (float)WHEEL_DELTA * 40.0f;
            npl_ui_eq_push(win->eq, &ev, NULL, 0);
            return 0;

        case WM_KEYDOWN:
        case WM_SYSKEYDOWN:
            ev.type = NPL_UI_EVT_KEY_DOWN;
            ev.a = win32_translate_vk(wp);
            ev.b = (int32_t)((lp >> 16) & 0xFF);
            ev.mods = win32_mods();
            npl_ui_eq_push(win->eq, &ev, NULL, 0);
            return 0;

        case WM_KEYUP:
        case WM_SYSKEYUP:
            ev.type = NPL_UI_EVT_KEY_UP;
            ev.a = win32_translate_vk(wp);
            ev.b = (int32_t)((lp >> 16) & 0xFF);
            ev.mods = win32_mods();
            npl_ui_eq_push(win->eq, &ev, NULL, 0);
            return 0;

        case WM_CHAR: {
            uint32_t cp = (uint32_t)wp;
            if (cp >= 0xD800 && cp <= 0xDBFF) {
                win->high_surrogate = (uint16_t)cp;
                return 0;
            }
            if (cp >= 0xDC00 && cp <= 0xDFFF && win->high_surrogate) {
                cp = 0x10000u + (((uint32_t)(win->high_surrogate - 0xD800u) << 10) |
                                 (uint32_t)(cp - 0xDC00u));
                win->high_surrogate = 0;
            } else {
                win->high_surrogate = 0;
            }
            if (cp >= 32 && cp != 127) {
                ev.type = NPL_UI_EVT_CHAR;
                ev.a = (int32_t)cp;
                ev.mods = win32_mods();
                npl_ui_eq_push(win->eq, &ev, NULL, 0);
            }
            return 0;
        }

        case WM_IME_STARTCOMPOSITION:
            ev.type = NPL_UI_EVT_IME_START;
            npl_ui_eq_push(win->eq, &ev, NULL, 0);
            return DefWindowProcW(hwnd, msg, wp, lp);

        case WM_IME_COMPOSITION: {
            HIMC himc = ImmGetContext(hwnd);
            if (himc) {
                if (lp & GCS_COMPSTR) {
                    win32_push_ime_str(win, himc, GCS_COMPSTR, NPL_UI_EVT_IME_PREEDIT);
                }
                if (lp & GCS_RESULTSTR) {
                    win32_push_ime_str(win, himc, GCS_RESULTSTR, NPL_UI_EVT_IME_COMMIT);
                }
                ImmReleaseContext(hwnd, himc);
            }
            if (lp & GCS_RESULTSTR) return 0;
            return DefWindowProcW(hwnd, msg, wp, lp);
        }

        case WM_IME_ENDCOMPOSITION:
            ev.type = NPL_UI_EVT_IME_END;
            npl_ui_eq_push(win->eq, &ev, NULL, 0);
            return DefWindowProcW(hwnd, msg, wp, lp);

        case WM_SETFOCUS:
        case WM_KILLFOCUS:
            ev.type = NPL_UI_EVT_FOCUS;
            ev.a = (msg == WM_SETFOCUS) ? 1 : 0;
            npl_ui_eq_push(win->eq, &ev, NULL, 0);
            return 0;

        case WM_SETCURSOR:
            if (LOWORD(lp) == HTCLIENT) {
                SetCursor(win->cursor ? win->cursor
                                      : LoadCursorW(NULL, IDC_ARROW));
                return TRUE;
            }
            return DefWindowProcW(hwnd, msg, wp, lp);

        case NPL_UI_WM_WAKE:
            ev.type = NPL_UI_EVT_WAKE;
            npl_ui_eq_push(win->eq, &ev, NULL, 0);
            return 0;

        default:
            return DefWindowProcW(hwnd, msg, wp, lp);
    }
}

NplUiPlatformWindow *npl_ui_platform_create_window(
    const char *title, int width, int height, NplUiEventQueue *eq,
    NplUiNativeSurface *out_surface)
{
    static int class_registered = 0;
    NplUiPlatformWindow *win;
    HINSTANCE hinst = GetModuleHandleW(NULL);
    wchar_t wtitle[256];
    RECT rc;

    win32_enable_hidpi();

    if (!class_registered) {
        WNDCLASSEXW wc;
        memset(&wc, 0, sizeof(wc));
        wc.cbSize = sizeof(wc);
        wc.style = CS_HREDRAW | CS_VREDRAW | CS_OWNDC;
        wc.lpfnWndProc = win32_wndproc;
        wc.hInstance = hinst;
        wc.hCursor = LoadCursorW(NULL, MAKEINTRESOURCEW(32512));
        wc.lpszClassName = NPL_UI_WIN_CLASS;
        if (RegisterClassExW(&wc)) class_registered = 1;
    }

    win = (NplUiPlatformWindow *)calloc(1, sizeof(*win));
    if (!win) return NULL;
    win->hinstance = hinst;
    win->eq = eq;
    win->scale = 1.0f;

    if (!title) title = "NPL UI";
    MultiByteToWideChar(CP_UTF8, 0, title, -1, wtitle, 256);
    wtitle[255] = 0;

    rc.left = 0; rc.top = 0; rc.right = width; rc.bottom = height;
    AdjustWindowRect(&rc, WS_OVERLAPPEDWINDOW, FALSE);

    win->hwnd = CreateWindowExW(
        0, NPL_UI_WIN_CLASS, wtitle, WS_OVERLAPPEDWINDOW,
        CW_USEDEFAULT, CW_USEDEFAULT,
        rc.right - rc.left, rc.bottom - rc.top,
        NULL, NULL, hinst, NULL);
    if (!win->hwnd) {
        free(win);
        return NULL;
    }

    SetWindowLongPtrW(win->hwnd, GWLP_USERDATA, (LONG_PTR)win);
    win->scale = win32_dpi_scale(win->hwnd);
    GetClientRect(win->hwnd, &rc);
    win->width = rc.right - rc.left;
    win->height = rc.bottom - rc.top;

    ShowWindow(win->hwnd, SW_SHOW);
    UpdateWindow(win->hwnd);

    if (out_surface) {
        out_surface->kind = NPL_UI_SURFACE_WIN32;
        out_surface->ptr1 = win->hwnd;
        out_surface->ptr2 = win->hinstance;
        out_surface->id = 0;
    }
    return win;
}

void npl_ui_platform_destroy_window(NplUiPlatformWindow *win)
{
    if (!win) return;
    if (win->hwnd) {
        SetWindowLongPtrW(win->hwnd, GWLP_USERDATA, 0);
        DestroyWindow(win->hwnd);
        win->hwnd = NULL;
    }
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
    MSG msg;
    (void)win;
    while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
}

void npl_ui_platform_wait_events(NplUiPlatformWindow *win, int timeout_ms)
{
    DWORD wait = timeout_ms < 0 ? INFINITE : (DWORD)timeout_ms;
    MsgWaitForMultipleObjects(0, NULL, FALSE, wait, QS_ALLINPUT);
    npl_ui_platform_poll_events(win);
}

void npl_ui_platform_wake(NplUiPlatformWindow *win)
{
    if (win && win->hwnd) {
        PostMessageW(win->hwnd, NPL_UI_WM_WAKE, 0, 0);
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
    LPCWSTR name;
    if (!win || !win->hwnd) return;
    switch (cursor) {
        case NPL_UI_CURSOR_POINTER: name = IDC_HAND; break;
        case NPL_UI_CURSOR_TEXT: name = IDC_IBEAM; break;
        case NPL_UI_CURSOR_EW_RESIZE: name = IDC_SIZEWE; break;
        case NPL_UI_CURSOR_NS_RESIZE: name = IDC_SIZENS; break;
        case NPL_UI_CURSOR_CROSSHAIR: name = IDC_CROSS; break;
        default: name = IDC_ARROW; break;
    }
    win->cursor = LoadCursorW(NULL, name);
    if (win->cursor && GetCapture() != win->hwnd) SetCursor(win->cursor);
}

void npl_ui_platform_set_appearance(NplUiPlatformWindow *win, int mode)
{
    (void)win; (void)mode;
}

void npl_ui_platform_set_ime_rect(NplUiPlatformWindow *win, int x, int y,
                                  int w, int h)
{
    HIMC himc;
    COMPOSITIONFORM cf;
    CANDIDATEFORM cand;
    if (!win || !win->hwnd) return;
    himc = ImmGetContext(win->hwnd);
    if (!himc) return;
    memset(&cf, 0, sizeof(cf));
    cf.dwStyle = CFS_POINT;
    cf.ptCurrentPos.x = (LONG)(x * win->scale);
    cf.ptCurrentPos.y = (LONG)((y + h) * win->scale);
    ImmSetCompositionWindow(himc, &cf);

    memset(&cand, 0, sizeof(cand));
    cand.dwIndex = 0;
    cand.dwStyle = CFS_EXCLUDE;
    cand.ptCurrentPos.x = (LONG)(x * win->scale);
    cand.ptCurrentPos.y = (LONG)((y + h) * win->scale);
    cand.rcArea.left = (LONG)(x * win->scale);
    cand.rcArea.top = (LONG)(y * win->scale);
    cand.rcArea.right = (LONG)((x + w) * win->scale);
    cand.rcArea.bottom = (LONG)((y + h) * win->scale);
    ImmSetCandidateWindow(himc, &cand);
    ImmReleaseContext(win->hwnd, himc);
}

int npl_ui_platform_get_title(NplUiPlatformWindow *win, char *out_utf8,
                              size_t cap)
{
    wchar_t wide[512];
    int n;
    if (!win || !win->hwnd || !out_utf8 || cap == 0) return -1;
    n = GetWindowTextW(win->hwnd, wide, (int)(sizeof(wide) / sizeof(wide[0])));
    if (n <= 0) return -1;
    n = WideCharToMultiByte(CP_UTF8, 0, wide, n, out_utf8, (int)cap, NULL, NULL);
    if (n <= 0) return -1;
    if ((size_t)n >= cap) n = (int)cap - 1;
    out_utf8[n] = '\0';
    return n;
}

int npl_ui_platform_clipboard_get(NplUiPlatformWindow *win, char *out_utf8,
                                  size_t cap)
{
    HANDLE hdata;
    const wchar_t *wstr;
    int len;
    if (!out_utf8 || cap == 0) return -1;
    if (!OpenClipboard(win ? win->hwnd : NULL)) return -1;
    hdata = GetClipboardData(CF_UNICODETEXT);
    if (!hdata) {
        CloseClipboard();
        return 0;
    }
    wstr = (const wchar_t *)GlobalLock(hdata);
    if (!wstr) {
        CloseClipboard();
        return -1;
    }
    len = WideCharToMultiByte(CP_UTF8, 0, wstr, -1, out_utf8, (int)cap, NULL, NULL);
    GlobalUnlock(hdata);
    CloseClipboard();
    return len > 0 ? len - 1 : 0;
}

int npl_ui_platform_clipboard_set(NplUiPlatformWindow *win, const char *utf8,
                                  size_t len)
{
    int wlen;
    HGLOBAL hmem;
    wchar_t *dst;
    if (!utf8) return -1;
    wlen = MultiByteToWideChar(CP_UTF8, 0, utf8, (int)len, NULL, 0);
    hmem = GlobalAlloc(GMEM_MOVEABLE, (size_t)(wlen + 1) * sizeof(wchar_t));
    if (!hmem) return -1;
    dst = (wchar_t *)GlobalLock(hmem);
    if (!dst) {
        GlobalFree(hmem);
        return -1;
    }
    MultiByteToWideChar(CP_UTF8, 0, utf8, (int)len, dst, wlen);
    dst[wlen] = 0;
    GlobalUnlock(hmem);

    if (!OpenClipboard(win ? win->hwnd : NULL)) {
        GlobalFree(hmem);
        return -1;
    }
    EmptyClipboard();
    if (!SetClipboardData(CF_UNICODETEXT, hmem)) {
        GlobalFree(hmem);
        CloseClipboard();
        return -1;
    }
    CloseClipboard();
    return 0;
}

#endif /* _WIN32 */
