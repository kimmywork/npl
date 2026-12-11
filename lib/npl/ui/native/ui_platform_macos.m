/*
 * ui_platform_macos.m — macOS AppKit / CAMetalLayer / NSTextInputClient
 * native window, input, CJK IME, clipboard, and main-queue wakeup for L0.
 */

#ifdef __APPLE__

#import <Cocoa/Cocoa.h>
#import <QuartzCore/CAMetalLayer.h>
#include "ui_internal.h"
#include <stdlib.h>
#include <string.h>

@interface NplUiContentView : NSView <NSTextInputClient> {
@public
    NplUiEventQueue *eq;
    NSRect imeRect;
    NSMutableAttributedString *markedText;
    NSRange markedRange;
    NSRange selectedRange;
}
@end

struct NplUiPlatformWindow;

@interface NplUiWindowDelegate : NSObject <NSWindowDelegate> {
@public
    NplUiEventQueue *eq;
    int *widthPtr;
    int *heightPtr;
    float *scalePtr;
    struct NplUiPlatformWindow *owner;
}
@end

struct NplUiPlatformWindow {
    NSWindow *window;
    NplUiContentView *view;
    NplUiWindowDelegate *delegate;
    CAMetalLayer *metalLayer;
    NplUiEventQueue *eq;
    int width;
    int height;
    float scale;
    NplUiLiveResizeFn live_cb;
    void *live_userdata;
};

static uint32_t macos_mods(NSEventModifierFlags flags)
{
    uint32_t m = 0;
    if (flags & NSEventModifierFlagShift) m |= NPL_UI_MOD_SHIFT;
    if (flags & NSEventModifierFlagControl) m |= NPL_UI_MOD_CTRL;
    if (flags & NSEventModifierFlagOption) m |= NPL_UI_MOD_ALT;
    if (flags & NSEventModifierFlagCommand) m |= NPL_UI_MOD_SUPER;
    return m;
}

static int32_t macos_translate_keycode(unsigned short kc)
{
    switch (kc) {
        case 51: return NPL_UI_KEY_BACKSPACE;
        case 48: return NPL_UI_KEY_TAB;
        case 36: return NPL_UI_KEY_ENTER;
        case 53: return NPL_UI_KEY_ESCAPE;
        case 49: return NPL_UI_KEY_SPACE;
        case 117: return NPL_UI_KEY_DELETE;
        case 123: return NPL_UI_KEY_LEFT;
        case 124: return NPL_UI_KEY_RIGHT;
        case 126: return NPL_UI_KEY_UP;
        case 125: return NPL_UI_KEY_DOWN;
        case 115: return NPL_UI_KEY_HOME;
        case 119: return NPL_UI_KEY_END;
        case 116: return NPL_UI_KEY_PAGE_UP;
        case 121: return NPL_UI_KEY_PAGE_DOWN;
        default: return (int32_t)kc;
    }
}

static int macos_is_special_keycode(unsigned short kc)
{
    switch (kc) {
        case 51: case 48: case 36: case 53: case 49: case 117:
        case 123: case 124: case 126: case 125:
        case 115: case 119: case 116: case 121:
            return 1;
        default:
            return 0;
    }
}

/* Command/control shortcuts need their character code (A=65, Z=90), not the
 * physical hardware key code, so Scheme can share the same Ctrl/Cmd logic on
 * every platform. */
static int32_t macos_event_keycode(NSEvent *event, NSUInteger mods)
{
    unsigned short kc = [event keyCode];
    int32_t code = macos_translate_keycode(kc);
    if ((mods & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) &&
        !macos_is_special_keycode(kc)) {
        NSString *chars = [event charactersIgnoringModifiers];
        if ([chars length] == 1) {
            unichar ch = [chars characterAtIndex:0];
            if (ch < 128) return (int32_t)(ch >= 'a' && ch <= 'z' ? ch - 32 : ch);
        }
    }
    return code;
}

@implementation NplUiWindowDelegate
- (BOOL)windowShouldClose:(NSWindow *)sender
{
    (void)sender;
    if (eq) {
        NplUiEvent ev;
        memset(&ev, 0, sizeof(ev));
        ev.type = NPL_UI_EVT_CLOSE;
        npl_ui_eq_push(eq, &ev, NULL, 0);
    }
    return NO;
}

- (void)windowWillStartLiveResize:(NSNotification *)notification
{
    (void)notification;
    if (owner && owner->metalLayer) {
        owner->metalLayer.presentsWithTransaction = YES;
    }
}

- (void)windowDidEndLiveResize:(NSNotification *)notification
{
    (void)notification;
    if (owner && owner->metalLayer) {
        owner->metalLayer.presentsWithTransaction = NO;
    }
}

- (void)windowDidResize:(NSNotification *)notification
{
    NSWindow *w = (NSWindow *)notification.object;
    NSRect content = [w contentRectForFrameRect:[w frame]];
    CGFloat sc = [w backingScaleFactor];
    int pw, ph;
    if (sc <= 0.0) sc = 1.0;
    pw = (int)(content.size.width * sc);
    ph = (int)(content.size.height * sc);
    if (widthPtr) *widthPtr = pw;
    if (heightPtr) *heightPtr = ph;
    if (scalePtr) *scalePtr = (float)sc;
    if (owner && owner->metalLayer) {
        owner->metalLayer.drawableSize = CGSizeMake((CGFloat)pw, (CGFloat)ph);
        if (owner->live_cb) {
            owner->live_cb(owner->live_userdata, pw, ph, (float)sc);
        }
    }
    if (eq) {
        NplUiEvent ev;
        memset(&ev, 0, sizeof(ev));
        ev.type = NPL_UI_EVT_RESIZE;
        ev.a = (int)(content.size.width * sc);
        ev.b = (int)(content.size.height * sc);
        ev.f0 = (float)sc;
        npl_ui_eq_push(eq, &ev, NULL, 0);
    }
}

- (void)windowDidBecomeKey:(NSNotification *)notification
{
    (void)notification;
    if (eq) {
        NplUiEvent ev;
        memset(&ev, 0, sizeof(ev));
        ev.type = NPL_UI_EVT_FOCUS;
        ev.a = 1;
        npl_ui_eq_push(eq, &ev, NULL, 0);
    }
}

- (void)windowDidResignKey:(NSNotification *)notification
{
    (void)notification;
    if (eq) {
        NplUiEvent ev;
        memset(&ev, 0, sizeof(ev));
        ev.type = NPL_UI_EVT_FOCUS;
        ev.a = 0;
        npl_ui_eq_push(eq, &ev, NULL, 0);
    }
}
@end

@implementation NplUiContentView
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)isFlipped { return YES; }

- (void)mouseMoved:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NplUiEvent ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = NPL_UI_EVT_MOUSE_MOVE;
    ev.mods = macos_mods([event modifierFlags]);
    ev.f0 = (float)p.x;
    ev.f1 = (float)p.y;
    npl_ui_eq_push(eq, &ev, NULL, 0);
}

- (void)mouseDragged:(NSEvent *)event { [self mouseMoved:event]; }

- (void)mouseDown:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NplUiEvent ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = NPL_UI_EVT_MOUSE_DOWN;
    ev.a = 0;
    ev.mods = macos_mods([event modifierFlags]);
    ev.f0 = (float)p.x;
    ev.f1 = (float)p.y;
    npl_ui_eq_push(eq, &ev, NULL, 0);
}

- (void)mouseUp:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NplUiEvent ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = NPL_UI_EVT_MOUSE_UP;
    ev.a = 0;
    ev.mods = macos_mods([event modifierFlags]);
    ev.f0 = (float)p.x;
    ev.f1 = (float)p.y;
    npl_ui_eq_push(eq, &ev, NULL, 0);
}

- (void)rightMouseDown:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NplUiEvent ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = NPL_UI_EVT_MOUSE_DOWN;
    ev.a = 1;
    ev.mods = macos_mods([event modifierFlags]);
    ev.f0 = (float)p.x;
    ev.f1 = (float)p.y;
    npl_ui_eq_push(eq, &ev, NULL, 0);
}

- (void)rightMouseUp:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NplUiEvent ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = NPL_UI_EVT_MOUSE_UP;
    ev.a = 1;
    ev.mods = macos_mods([event modifierFlags]);
    ev.f0 = (float)p.x;
    ev.f1 = (float)p.y;
    npl_ui_eq_push(eq, &ev, NULL, 0);
}

- (void)scrollWheel:(NSEvent *)event
{
    NplUiEvent ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = NPL_UI_EVT_MOUSE_WHEEL;
    ev.mods = macos_mods([event modifierFlags]);
    ev.a = 0;
    ev.b = [event hasPreciseScrollingDeltas] ? 1 : 0;
    ev.f0 = (float)[event scrollingDeltaX];
    ev.f1 = (float)[event scrollingDeltaY];
    npl_ui_eq_push(eq, &ev, NULL, 0);
}

- (void)keyDown:(NSEvent *)event
{
    NplUiEvent ev;
    NSUInteger mods = [event modifierFlags];
    memset(&ev, 0, sizeof(ev));
    ev.type = NPL_UI_EVT_KEY_DOWN;
    ev.a = macos_event_keycode(event, mods);
    ev.b = (int32_t)[event keyCode];
    ev.mods = macos_mods(mods);
    npl_ui_eq_push(eq, &ev, NULL, 0);
    [self interpretKeyEvents:@[event]];
}

- (void)keyUp:(NSEvent *)event
{
    NplUiEvent ev;
    NSUInteger mods = [event modifierFlags];
    memset(&ev, 0, sizeof(ev));
    ev.type = NPL_UI_EVT_KEY_UP;
    ev.a = macos_event_keycode(event, mods);
    ev.b = (int32_t)[event keyCode];
    ev.mods = macos_mods([event modifierFlags]);
    npl_ui_eq_push(eq, &ev, NULL, 0);
}

/* NSTextInputClient for native CJK IME */
- (void)insertText:(id)string replacementRange:(NSRange)replacementRange
{
    (void)replacementRange;
    NSString *str = [string isKindOfClass:[NSAttributedString class]]
        ? [(NSAttributedString *)string string] : (NSString *)string;
    const char *utf8 = [str UTF8String];
    if (utf8 && utf8[0] != '\0') {
        size_t len = strlen(utf8);
        NplUiEvent ev;
        memset(&ev, 0, sizeof(ev));
        ev.type = NPL_UI_EVT_IME_COMMIT;
        ev.a = (int32_t)len;
        npl_ui_eq_push(eq, &ev, utf8, (uint32_t)len);
    }
    markedRange = NSMakeRange(NSNotFound, 0);
}

- (void)setMarkedText:(id)string selectedRange:(NSRange)selRange
     replacementRange:(NSRange)replacementRange
{
    (void)replacementRange;
    NSString *str = [string isKindOfClass:[NSAttributedString class]]
        ? [(NSAttributedString *)string string] : (NSString *)string;
    const char *utf8 = [str UTF8String];
    size_t len = utf8 ? strlen(utf8) : 0;
    markedRange = len > 0 ? NSMakeRange(0, [str length]) : NSMakeRange(NSNotFound, 0);
    selectedRange = selRange;
    NplUiEvent ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = NPL_UI_EVT_IME_PREEDIT;
    ev.a = (int32_t)len;
    ev.b = (int32_t)selRange.location;
    npl_ui_eq_push(eq, &ev, utf8, (uint32_t)len);
}

- (void)unmarkText
{
    markedRange = NSMakeRange(NSNotFound, 0);
    NplUiEvent ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = NPL_UI_EVT_IME_END;
    npl_ui_eq_push(eq, &ev, NULL, 0);
}

- (NSRange)selectedRange { return selectedRange; }
- (NSRange)markedRange { return markedRange; }
- (BOOL)hasMarkedText { return markedRange.location != NSNotFound; }
- (NSAttributedString *)attributedSubstringForProposedRange:(NSRange)range
                                                actualRange:(NSRangePointer)actualRange
{
    (void)range; (void)actualRange;
    return nil;
}
- (NSArray<NSAttributedStringKey> *)validAttributesForMarkedText { return @[]; }
- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actualRange
{
    (void)range; (void)actualRange;
    NSRect winRect = [self convertRect:imeRect toView:nil];
    return [[self window] convertRectToScreen:winRect];
}
- (NSUInteger)characterIndexForPoint:(NSPoint)point { (void)point; return 0; }
- (void)doCommandBySelector:(SEL)selector { (void)selector; }
@end

NplUiPlatformWindow *npl_ui_platform_create_window(
    const char *title, int width, int height, NplUiEventQueue *eq,
    NplUiNativeSurface *out_surface)
{
    @autoreleasepool {
        NplUiPlatformWindow *win;
        NSRect frame;
        NSWindowStyleMask style;
        CGFloat sc;

        if (![NSThread isMainThread]) return NULL;
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];

        win = (NplUiPlatformWindow *)calloc(1, sizeof(*win));
        if (!win) return NULL;
        win->eq = eq;

        frame = NSMakeRect(100, 100, width > 0 ? width : 800, height > 0 ? height : 600);
        style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;

        win->window = [[NSWindow alloc] initWithContentRect:frame
                                                  styleMask:style
                                                    backing:NSBackingStoreBuffered
                                                      defer:NO];
        [win->window setTitle:[NSString stringWithUTF8String:(title ? title : "NPL UI")]];
        [win->window setAcceptsMouseMovedEvents:YES];

        win->view = [[NplUiContentView alloc]
            initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)];
        win->view->eq = eq;
        win->view->markedRange = NSMakeRange(NSNotFound, 0);
        [win->view setWantsLayer:YES];
        win->metalLayer = [CAMetalLayer layer];
        sc = [win->window backingScaleFactor];
        if (sc <= 0.0) sc = 1.0;
        win->metalLayer.contentsScale = sc;
        win->metalLayer.contentsGravity = kCAGravityTopLeft;
        win->metalLayer.frame = win->view.bounds;
        win->metalLayer.drawableSize =
            CGSizeMake(frame.size.width * sc, frame.size.height * sc);
        win->view.layerContentsPlacement = NSViewLayerContentsPlacementTopLeft;
        [win->view setLayer:win->metalLayer];
        [win->window setContentView:win->view];

        win->delegate = [[NplUiWindowDelegate alloc] init];
        win->delegate->eq = eq;
        win->delegate->widthPtr = &win->width;
        win->delegate->heightPtr = &win->height;
        win->delegate->scalePtr = &win->scale;
        win->delegate->owner = win;
        [win->window setDelegate:win->delegate];

        win->scale = (float)sc;
        win->width = (int)(frame.size.width * sc);
        win->height = (int)(frame.size.height * sc);

        [win->window makeKeyAndOrderFront:nil];
        [win->window makeFirstResponder:win->view];
        [NSApp activateIgnoringOtherApps:YES];

        if (out_surface) {
            out_surface->kind = NPL_UI_SURFACE_METAL;
            out_surface->ptr1 = (__bridge void *)win->metalLayer;
            out_surface->ptr2 = NULL;
            out_surface->id = 0;
        }
        return win;
    }
}

void npl_ui_platform_destroy_window(NplUiPlatformWindow *win)
{
    if (!win) return;
    @autoreleasepool {
        if (win->window) {
            [win->window setDelegate:nil];
            [win->window close];
            win->window = nil;
        }
        win->view = nil;
        win->delegate = nil;
        win->metalLayer = nil;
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
    (void)win;
    @autoreleasepool {
        NSEvent *e;
        while ((e = [NSApp nextEventMatchingMask:NSEventMaskAny
                                       untilDate:[NSDate distantPast]
                                          inMode:NSDefaultRunLoopMode
                                         dequeue:YES]) != nil) {
            [NSApp sendEvent:e];
        }
        [NSApp updateWindows];
    }
}

void npl_ui_platform_wait_events(NplUiPlatformWindow *win, int timeout_ms)
{
    @autoreleasepool {
        NSDate *until = (timeout_ms < 0)
            ? [NSDate distantFuture]
            : [NSDate dateWithTimeIntervalSinceNow:(double)timeout_ms / 1000.0];
        NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny
                                        untilDate:until
                                           inMode:NSDefaultRunLoopMode
                                          dequeue:YES];
        if (e) [NSApp sendEvent:e];
        npl_ui_platform_poll_events(win);
    }
}

void npl_ui_platform_wake(NplUiPlatformWindow *win)
{
    NplUiEventQueue *eq = win ? win->eq : NULL;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (eq) {
            NplUiEvent ev;
            memset(&ev, 0, sizeof(ev));
            ev.type = NPL_UI_EVT_WAKE;
            npl_ui_eq_push(eq, &ev, NULL, 0);
        }
        NSEvent *ev = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                         location:NSMakePoint(0, 0)
                                    modifierFlags:0
                                        timestamp:0
                                     windowNumber:0
                                          context:nil
                                          subtype:0
                                            data1:0
                                            data2:0];
        [NSApp postEvent:ev atStart:NO];
    });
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
    NSCursor *c;
    (void)win;
    switch (cursor) {
        case NPL_UI_CURSOR_POINTER: c = [NSCursor pointingHandCursor]; break;
        case NPL_UI_CURSOR_TEXT: c = [NSCursor IBeamCursor]; break;
        case NPL_UI_CURSOR_EW_RESIZE: c = [NSCursor resizeLeftRightCursor]; break;
        case NPL_UI_CURSOR_NS_RESIZE: c = [NSCursor resizeUpDownCursor]; break;
        case NPL_UI_CURSOR_CROSSHAIR: c = [NSCursor crosshairCursor]; break;
        default: c = [NSCursor arrowCursor]; break;
    }
    if (c) [c set];
}

void npl_ui_platform_set_appearance(NplUiPlatformWindow *win, int mode)
{
    if (!win || !win->window) return;
    @autoreleasepool {
        if (mode == 1) {
            [win->window setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]];
            [win->window setBackgroundColor:[NSColor colorWithCalibratedWhite:0.05 alpha:1.0]];
        } else if (mode == 2) {
            [win->window setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameAqua]];
            [win->window setBackgroundColor:[NSColor colorWithCalibratedWhite:0.96 alpha:1.0]];
        } else {
            [win->window setAppearance:nil];
        }
        [win->window setTitlebarAppearsTransparent:YES];
    }
}

void npl_ui_platform_set_ime_rect(NplUiPlatformWindow *win, int x, int y,
                                  int w, int h)
{
    if (win && win->view) {
        win->view->imeRect = NSMakeRect(x, y, w, h);
    }
}

int npl_ui_platform_get_title(NplUiPlatformWindow *win, char *out_utf8,
                              size_t cap)
{
    if (!win || !win->window || !out_utf8 || cap == 0) return -1;
    @autoreleasepool {
        NSString *title = [win->window title];
        const char *utf8 = title ? [title UTF8String] : NULL;
        size_t n;
        if (!utf8) return -1;
        n = strlen(utf8);
        if (n >= cap) n = cap - 1;
        memcpy(out_utf8, utf8, n);
        out_utf8[n] = '\0';
        return (int)n;
    }
}

int npl_ui_platform_clipboard_get(NplUiPlatformWindow *win, char *out_utf8,
                                  size_t cap)
{
    (void)win;
    @autoreleasepool {
        NSPasteboard *pb = [NSPasteboard generalPasteboard];
        NSString *str = [pb stringForType:NSPasteboardTypeString];
        if (!str || !out_utf8 || cap == 0) return 0;
        const char *utf8 = [str UTF8String];
        if (!utf8) return 0;
        size_t n = strlen(utf8);
        if (n > cap) n = cap;
        memcpy(out_utf8, utf8, n);
        return (int)n;
    }
}

int npl_ui_platform_clipboard_set(NplUiPlatformWindow *win, const char *utf8,
                                  size_t len)
{
    (void)win;
    @autoreleasepool {
        NSPasteboard *pb = [NSPasteboard generalPasteboard];
        NSString *str = [[NSString alloc] initWithBytes:utf8
                                                 length:len
                                               encoding:NSUTF8StringEncoding];
        if (!str) return -1;
        [pb clearContents];
        return [pb setString:str forType:NSPasteboardTypeString] ? 0 : -1;
    }
}

#endif /* __APPLE__ */
