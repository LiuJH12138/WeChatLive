#define _POSIX_C_SOURCE 200809L
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/Xatom.h>
#include <X11/keysym.h>
#include <X11/XKBlib.h>
#include <X11/extensions/XTest.h>
#include <X11/extensions/XShm.h>
#include <X11/extensions/Xfixes.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <unistd.h>
#include <sys/ipc.h>
#include <sys/shm.h>
#include <signal.h>
#include <jpeglib.h>

#define WXL5_MAGIC      0x35584c57u
#define PKT_FRAME       (0u << 8)
#define PKT_CLIP_TEXT   (1u << 8)
#define PKT_CLIP_PNG    (2u << 8)

#define FLAG_CHANGED     1u
#define FLAG_MOVED       2u
#define FLAG_V5          4u
#define FLAG_MAIN_OK     8u
#define FLAG_MAIN_FAIL  16u
#define FLAG_INPUT_OK   32u
#define FLAG_INPUT_FAIL 64u
#define FLAG_READONLY  128u

#define MAX_TEXT_BYTES  131072u
#define MAX_CLIP_TEXT   262144u
#define MAX_IMAGE_BYTES (8u * 1024u * 1024u)
#define MAX_LINE_BYTES  (MAX_TEXT_BYTES * 2u + 128u)

static int W, H;
static Display *d;
static Window root;
static Atom atom_active, atom_wm_name, atom_client_list;
static Atom atom_wm_state, atom_max_horz, atom_max_vert;
static Atom clipboard, targets, utf8_string, plain_utf8, string_atom, uri_list, gnome_files, image_png, atom_incr, prop_clip;

static int readonly_mode;
static uint32_t event_id;
static unsigned seq_num;
static unsigned move_step;
static Window demo;
static int home_x, home_y;
static volatile sig_atomic_t stopping;
static unsigned held_buttons;
static uint64_t active_until;
static int fast_capture;

static int has_xfixes;
static int xfixes_event_base;

static void on_signal(int sig) { (void)sig; stopping = 1; }

static uint64_t micros(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000000ULL + (uint64_t)t.tv_nsec / 1000ULL;
}

static int write_all(const unsigned char *p, size_t remaining) {
    while (remaining) {
        ssize_t n = write(STDOUT_FILENO, p, remaining);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return 0;
        remaining -= (size_t)n;
        p += n;
    }
    return 1;
}

static int send_packet(uint32_t pkt_type, uint32_t flags, uint32_t seq, uint32_t ack,
                       uint32_t dims, const unsigned char *payload, size_t size) {
    uint32_t header[6] = {
        WXL5_MAGIC,
        (uint32_t)size,
        seq,
        ack,
        (flags & 0xffu) | (pkt_type & 0xff00u),
        dims
    };
    if (!write_all((const unsigned char *)header, sizeof header)) return 0;
    if (size && payload && !write_all(payload, size)) return 0;
    return 1;
}

static Window active(void) {
    Atom type; int format; unsigned long n, after; unsigned char *v = NULL;
    Window w = None;
    if (XGetWindowProperty(d, root, atom_active,
        0, 1, False, XA_WINDOW, &type, &format, &n, &after, &v) == Success && n == 1 && format == 32)
        w = *(Window *)v;
    if (v) XFree(v);
    return w;
}

static int client_window(Window w) {
    if (w == None) return 0;
    XClassHint hint = {0};
    if (!XGetClassHint(d, w, &hint)) return 0;
    int ok = hint.res_class && (!strcasecmp(hint.res_class, "wechat") || !strcasecmp(hint.res_class, "weixin"));
    if (hint.res_class) XFree(hint.res_class);
    if (hint.res_name) XFree(hint.res_name);
    return ok;
}

static int is_main(Window w) {
    Window parent; XWindowAttributes a; XTextProperty title = {0};
    if (!client_window(w) || XGetTransientForHint(d, w, &parent) ||
        !XGetWindowAttributes(d, w, &a) || a.width < 420 || a.height < 408) return 0;
    if (!XGetTextProperty(d, w, &title, atom_wm_name) &&
        !XGetWMName(d, w, &title)) return 0;
    const char *name = (const char *)title.value;
    int match = title.format == 8 && name && strlen(name) == title.nitems &&
        (!strcmp(name, "Weixin") || !strcmp(name, "WeChat") || !strcmp(name, "微信"));
    if (title.value) XFree(title.value);
    return match;
}

static Window find_main(void) {
    Atom type; int format; unsigned long n, after; unsigned char *data = NULL;
    Window target = None;
    if (XGetWindowProperty(d, root, atom_client_list,
        0, 256, False, XA_WINDOW, &type, &format, &n, &after, &data) == Success &&
        type == XA_WINDOW && format == 32 && !after) {
        Window *list = (Window *)data;
        for (unsigned long i = 0; i < n; i++) {
            if (!is_main(list[i])) continue;
            if (target) { target = None; break; }
            target = list[i];
        }
    }
    if (data) XFree(data);
    return target;
}

static Window request_main(void) {
    Window target = find_main();
    if (!target) return None;
    XEvent e = {0};
    e.xclient.type = ClientMessage;
    e.xclient.display = d;
    e.xclient.window = target;
    e.xclient.message_type = atom_active;
    e.xclient.format = 32;
    e.xclient.data.l[0] = 2;
    e.xclient.data.l[1] = CurrentTime;
    if (!XSendEvent(d, root, False, SubstructureRedirectMask | SubstructureNotifyMask, &e)) return None;
    XFlush(d);
    return target;
}

static int request_fit(int maximize) {
    Window target = find_main();
    if (!target) return 0;
    XEvent act = {0};
    act.xclient.type = ClientMessage;
    act.xclient.display = d;
    act.xclient.window = target;
    act.xclient.message_type = atom_active;
    act.xclient.format = 32;
    act.xclient.data.l[0] = 2;
    act.xclient.data.l[1] = CurrentTime;
    XSendEvent(d, root, False, SubstructureRedirectMask | SubstructureNotifyMask, &act);

    XEvent st = {0};
    st.xclient.type = ClientMessage;
    st.xclient.display = d;
    st.xclient.window = target;
    st.xclient.message_type = atom_wm_state;
    st.xclient.format = 32;
    st.xclient.data.l[0] = maximize ? 1 : 0; // _NET_WM_STATE_ADD / _NET_WM_STATE_REMOVE
    st.xclient.data.l[1] = (long)atom_max_horz;
    st.xclient.data.l[2] = (long)atom_max_vert;
    st.xclient.data.l[3] = 2;
    XSendEvent(d, root, False, SubstructureRedirectMask | SubstructureNotifyMask, &st);
    XFlush(d);
    return 1;
}

static Window requested;
static uint64_t deadline;
static uint32_t request_id, home_flags, edit_status;

static void check_main(void) {
    if (!request_id) return;
    if (requested && active() == requested) home_flags = FLAG_MAIN_OK;
    else if (!requested || micros() >= deadline) home_flags = FLAG_MAIN_FAIL;
    else return;
    edit_status = 0;
    event_id = request_id;
    request_id = 0;
}

static int (*previous_error)(Display *, XErrorEvent *);
static int x_error(Display *display, XErrorEvent *e) {
    if (e->error_code == BadWindow || e->error_code == BadDrawable || e->error_code == BadMatch) return 0;
    return previous_error(display, e);
}

static void begin_demo(void) {
    Window w = active();
    XWindowAttributes a;
    if (demo || !client_window(w) || !XGetWindowAttributes(d, w, &a)
        || a.map_state != IsViewable || a.width != 280 || a.height != 380) return;
    int left, top; Window child;
    if (!XTranslateCoordinates(d, w, root, 0, 0, &left, &top, &child)
        || abs(left - (W - a.width) / 2) > 3 || abs(top - (H - a.height) / 2) > 3) return;
    Window r = None, parent = None, *children = NULL;
    unsigned n = 0;
    while (XQueryTree(d, w, &r, &parent, &children, &n)) {
        if (children) XFree(children);
        children = NULL;
        if (parent == root) break;
        if (parent == None) return;
        w = parent;
    }
    if (parent != root || !XGetWindowAttributes(d, w, &a) || a.x < 70 || a.x + a.width > W - 70) return;
    home_x = a.x; home_y = a.y;
    demo = w; move_step = 0;
}

static void stop_demo(void) {
    if (!demo) return;
    XMoveWindow(d, demo, home_x, home_y);
    XSync(d, False);
    demo = None;
}

static void advance_demo(void) {
    if (!demo) return;
    if (++move_step >= 180) { stop_demo(); return; }
    int k = (int)(move_step % 60);
    int dx = (k <= 15 ? k : k <= 45 ? 30 - k : k - 60) * 4;
    XMoveWindow(d, demo, home_x + dx, home_y);
    XFlush(d);
}

static void release_all_buttons(void) {
    if (!held_buttons) return;
    for (unsigned b = 1; b <= 3; b++) {
        if (held_buttons & (1u << b)) {
            XTestFakeButtonEvent(d, b, False, CurrentTime);
            held_buttons &= ~(1u << b);
        }
    }
    XFlush(d);
}

static void pointer_move(int x, int y) {
    XTestFakeMotionEvent(d, DefaultScreen(d), x, y, CurrentTime);
    XFlush(d);
}

static void pointer_button(int x, int y, unsigned btn, int down) {
    if (x >= 0 && y >= 0 && x < W && y < H)
        XTestFakeMotionEvent(d, DefaultScreen(d), x, y, CurrentTime);
    XTestFakeButtonEvent(d, btn, down ? True : False, CurrentTime);
    if (btn >= 1 && btn <= 3) {
        if (down) held_buttons |= (1u << btn);
        else held_buttons &= ~(1u << btn);
    }
    XFlush(d);
}

static void pointer_click(int x, int y, unsigned btn, int count) {
    XTestFakeMotionEvent(d, DefaultScreen(d), x, y, CurrentTime);
    for (int i = 0; i < count; i++) {
        XTestFakeButtonEvent(d, btn, True, CurrentTime);
        XTestFakeButtonEvent(d, btn, False, CurrentTime);
    }
    XFlush(d);
}

enum { MOD_CTRL = 1, MOD_SHIFT = 2, MOD_ALT = 4 };

static void stroke_mods(KeySym sym, unsigned mods) {
    KeyCode key = XKeysymToKeycode(d, sym);
    KeyCode kc_ctrl = (mods & MOD_CTRL) ? XKeysymToKeycode(d, XK_Control_L) : 0;
    KeyCode kc_shift = (mods & MOD_SHIFT) ? XKeysymToKeycode(d, XK_Shift_L) : 0;
    KeyCode kc_alt = (mods & MOD_ALT) ? XKeysymToKeycode(d, XK_Alt_L) : 0;
    if (!key) return;
    if ((mods & MOD_CTRL) && !kc_ctrl) return;
    if ((mods & MOD_SHIFT) && !kc_shift) return;
    if ((mods & MOD_ALT) && !kc_alt) return;
    if (kc_ctrl) XTestFakeKeyEvent(d, kc_ctrl, True, 0);
    if (kc_shift) XTestFakeKeyEvent(d, kc_shift, True, 0);
    if (kc_alt) XTestFakeKeyEvent(d, kc_alt, True, 0);
    XTestFakeKeyEvent(d, key, True, 0);
    XTestFakeKeyEvent(d, key, False, 0);
    if (kc_alt) XTestFakeKeyEvent(d, kc_alt, False, 0);
    if (kc_shift) XTestFakeKeyEvent(d, kc_shift, False, 0);
    if (kc_ctrl) XTestFakeKeyEvent(d, kc_ctrl, False, 0);
    XFlush(d);
}

static int edit_key(const char *name) {
    if (!strcmp(name, "lineBack")) {
        stroke_mods(XK_Home, MOD_SHIFT);
        stroke_mods(XK_BackSpace, 0);
        return 1;
    }
    static const struct { const char *name; KeySym key; unsigned mods; } keys[] = {
        {"back",           XK_BackSpace, 0},
        {"delete",         XK_Delete,    0},
        {"escape",         XK_Escape,    0},
        {"return",         XK_Return,    0},
        {"shiftReturn",    XK_Return,    MOD_SHIFT},
        {"ctrlReturn",     XK_Return,    MOD_CTRL},
        {"tab",            XK_Tab,       0},
        {"shiftTab",       XK_Tab,       MOD_SHIFT},
        {"left",           XK_Left,      0},
        {"right",          XK_Right,     0},
        {"up",             XK_Up,        0},
        {"down",           XK_Down,      0},
        {"home",           XK_Home,      0},
        {"end",            XK_End,       0},
        {"pageUp",         XK_Page_Up,   0},
        {"pageDown",       XK_Page_Down, 0},
        {"shiftLeft",      XK_Left,      MOD_SHIFT},
        {"shiftRight",     XK_Right,     MOD_SHIFT},
        {"shiftUp",        XK_Up,        MOD_SHIFT},
        {"shiftDown",      XK_Down,      MOD_SHIFT},
        {"shiftHome",      XK_Home,      MOD_SHIFT},
        {"shiftEnd",       XK_End,       MOD_SHIFT},
        {"shiftPageUp",    XK_Page_Up,   MOD_SHIFT},
        {"shiftPageDown",  XK_Page_Down, MOD_SHIFT},
        {"wordLeft",       XK_Left,      MOD_CTRL},
        {"wordRight",      XK_Right,     MOD_CTRL},
        {"shiftWordLeft",  XK_Left,      MOD_CTRL | MOD_SHIFT},
        {"shiftWordRight", XK_Right,     MOD_CTRL | MOD_SHIFT},
        {"wordBack",       XK_BackSpace, MOD_CTRL},
        {"wordDelete",     XK_Delete,    MOD_CTRL},
        {"select",         XK_a,         MOD_CTRL},
        {"undo",           XK_z,         MOD_CTRL},
        {"redo",           XK_z,         MOD_CTRL | MOD_SHIFT},
        {"find",           XK_f,         MOD_CTRL},
        {"close",          XK_w,         MOD_CTRL}
    };
    for (unsigned i = 0; i < sizeof keys / sizeof *keys; i++) {
        if (!strcmp(keys[i].name, name)) {
            stroke_mods(keys[i].key, keys[i].mods);
            return 1;
        }
    }
    return 0;
}

static int hex_digit(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    return -1;
}

static int decode_hex_payload(char *s, int files, size_t *out_len) {
    size_t n = strlen(s);
    if (!n || (n & 1u) || n > MAX_TEXT_BYTES * 2u) return 0;
    for (size_t i = 0; i < n; i += 2) {
        int a = hex_digit(s[i]), b = hex_digit(s[i + 1]);
        if (a < 0 || b < 0) return 0;
        int c = a * 16 + b;
        if (!c || c == 127 || (c < 32 && c != 10 && c != 9 && !(files && c == 13))) return 0;
        s[i / 2] = (char)c;
    }
    s[n / 2] = 0;
    if (files) {
        const char *prefix = "file:///home/wechat/Downloads/WeChatLive/";
        size_t plen = strlen(prefix);
        char *p = s;
        int count = 0;
        while (*p) {
            if (++count > 9 || strncmp(p, prefix, plen)) return 0;
            p += plen;
            for (int i = 0; i < 32; i++) if (hex_digit(*p++) < 0) return 0;
            if (*p++ != '/') return 0;
            char *end = strstr(p, "\r\n");
            if (!end || end == p || *p == '.') return 0;
            for (; p < end; p++) if ((unsigned char)*p < 33 || *p == '/' || *p == '\\') return 0;
            p += 2;
        }
    }
    *out_len = n / 2;
    return 1;
}

// --- Outbound (Mac -> Linux) Clipboard Server ---
static Window owner;
static unsigned char *clip_data;
static size_t clip_len;
static char *clip_gnome;
static size_t clip_gnome_len;
static int clip_kind; // 0=none, 1=text, 2=files, 3=png
static uint64_t clip_expires;

// --- Inbound (Linux -> Mac) Clipboard Sync ---
enum { SYNC_IDLE = 0, SYNC_WAIT_TARGETS = 1, SYNC_WAIT_TEXT = 2, SYNC_WAIT_PNG = 3, SYNC_WAIT_INCR = 4 };
static Window clip_req;
static int sync_state;
static int sync_has_png;
static int sync_incr_kind; // 1=text, 2=png
static uint64_t sync_deadline;
static uint64_t pending_sync_at;
static unsigned char *incr_buf;
static size_t incr_len, incr_cap;

static void reset_sync(void) {
    sync_state = SYNC_IDLE;
    sync_has_png = 0;
    sync_incr_kind = 0;
    sync_deadline = 0;
    free(incr_buf);
    incr_buf = NULL;
    incr_len = incr_cap = 0;
}

static void start_clip_sync(void) {
    if (!clip_req || readonly_mode) return;
    Window cur = XGetSelectionOwner(d, clipboard);
    if (cur == None || cur == owner) return;
    reset_sync();
    sync_state = SYNC_WAIT_TARGETS;
    sync_deadline = micros() + 1500000ULL;
    XDeleteProperty(d, clip_req, prop_clip);
    XConvertSelection(d, clipboard, targets, prop_clip, clip_req, CurrentTime);
    XFlush(d);
}

static void clear_clip(void) {
    if (owner && XGetSelectionOwner(d, clipboard) == owner)
        XSetSelectionOwner(d, clipboard, None, CurrentTime);
    clip_expires = 0;
    clip_kind = 0;
    if (clip_data) { memset(clip_data, 0, clip_len); free(clip_data); clip_data = NULL; clip_len = 0; }
    if (clip_gnome) { memset(clip_gnome, 0, clip_gnome_len); free(clip_gnome); clip_gnome = NULL; clip_gnome_len = 0; }
    XFlush(d);
}

static int valid_png(const unsigned char *buf, size_t len) {
    static const unsigned char sig[8] = {0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'};
    return len >= 8 && len <= MAX_IMAGE_BYTES && memcmp(buf, sig, 8) == 0;
}

static void emit_synced_clip(int kind, const unsigned char *data, size_t len) {
    if (kind == 1) {
        if (len > 0 && len <= MAX_CLIP_TEXT) {
            if (!send_packet(PKT_CLIP_TEXT, FLAG_V5 | (readonly_mode ? FLAG_READONLY : 0),
                             seq_num, event_id, 0, data, len))
                stopping = 1;
        }
    } else if (kind == 2) {
        if (valid_png(data, len)) {
            if (!send_packet(PKT_CLIP_PNG, FLAG_V5 | (readonly_mode ? FLAG_READONLY : 0),
                             seq_num, event_id, 0, data, len))
                stopping = 1;
        }
    }
}

static void handle_selection_notify(XSelectionEvent *sev) {
    if (sev->requestor != clip_req || sync_state == SYNC_IDLE) return;
    if (sev->property == None) {
        if (sync_state == SYNC_WAIT_TEXT && sync_has_png) {
            sync_state = SYNC_WAIT_PNG;
            sync_deadline = micros() + 1500000ULL;
            XConvertSelection(d, clipboard, image_png, prop_clip, clip_req, CurrentTime);
            XFlush(d);
        } else {
            reset_sync();
        }
        return;
    }
    Atom actual_type = None;
    int actual_format = 0;
    unsigned long nitems = 0, bytes_after = 0;
    unsigned char *prop = NULL;
    if (XGetWindowProperty(d, clip_req, prop_clip, 0, (long)(MAX_IMAGE_BYTES / 4 + 16), True,
                           AnyPropertyType, &actual_type, &actual_format, &nitems, &bytes_after, &prop) != Success) {
        reset_sync();
        return;
    }
    if (sync_state == SYNC_WAIT_TARGETS) {
        Atom chosen_text = None;
        sync_has_png = 0;
        if (actual_type == XA_ATOM && actual_format == 32 && prop) {
            Atom *list = (Atom *)prop;
            for (unsigned long i = 0; i < nitems; i++) {
                if (list[i] == utf8_string) chosen_text = utf8_string;
                else if (list[i] == plain_utf8 && !chosen_text) chosen_text = plain_utf8;
                else if (list[i] == string_atom && !chosen_text) chosen_text = string_atom;
                else if (list[i] == image_png) sync_has_png = 1;
            }
        }
        if (prop) XFree(prop);
        if (chosen_text) {
            sync_state = SYNC_WAIT_TEXT;
            sync_deadline = micros() + 1500000ULL;
            XConvertSelection(d, clipboard, chosen_text, prop_clip, clip_req, CurrentTime);
            XFlush(d);
        } else if (sync_has_png) {
            sync_state = SYNC_WAIT_PNG;
            sync_deadline = micros() + 1500000ULL;
            XConvertSelection(d, clipboard, image_png, prop_clip, clip_req, CurrentTime);
            XFlush(d);
        } else {
            reset_sync();
        }
        return;
    }
    if (actual_type == atom_incr) {
        if (prop) XFree(prop);
        sync_incr_kind = (sync_state == SYNC_WAIT_TEXT) ? 1 : 2;
        sync_state = SYNC_WAIT_INCR;
        sync_deadline = micros() + 3000000ULL;
        return;
    }
    size_t len = (actual_format == 8 && prop) ? (size_t)nitems : 0;
    int was_text = (sync_state == SYNC_WAIT_TEXT);
    if (was_text && len == 0 && sync_has_png) {
        if (prop) XFree(prop);
        sync_state = SYNC_WAIT_PNG;
        sync_deadline = micros() + 1500000ULL;
        XConvertSelection(d, clipboard, image_png, prop_clip, clip_req, CurrentTime);
        XFlush(d);
        return;
    }
    if (len > 0 && prop) emit_synced_clip(was_text ? 1 : 2, prop, len);
    if (prop) XFree(prop);
    reset_sync();
}

static void handle_incr_property(XPropertyEvent *pev) {
    if (pev->window != clip_req || pev->atom != prop_clip || pev->state != PropertyNewValue ||
        sync_state != SYNC_WAIT_INCR) return;
    Atom actual_type = None;
    int actual_format = 0;
    unsigned long nitems = 0, bytes_after = 0;
    unsigned char *prop = NULL;
    if (XGetWindowProperty(d, clip_req, prop_clip, 0, (long)(MAX_IMAGE_BYTES / 4 + 16), True,
                           AnyPropertyType, &actual_type, &actual_format, &nitems, &bytes_after, &prop) != Success) {
        reset_sync();
        return;
    }
    if (nitems == 0) {
        if (prop) XFree(prop);
        if (incr_len > 0 && incr_buf) emit_synced_clip(sync_incr_kind, incr_buf, incr_len);
        reset_sync();
        return;
    }
    size_t limit = (sync_incr_kind == 1) ? MAX_CLIP_TEXT : MAX_IMAGE_BYTES;
    if (actual_format == 8 && prop && incr_len + (size_t)nitems <= limit) {
        if (incr_len + (size_t)nitems > incr_cap) {
            size_t ncap = incr_cap ? incr_cap * 2 : 65536;
            while (ncap < incr_len + (size_t)nitems) ncap *= 2;
            if (ncap > limit) ncap = limit;
            unsigned char *nb = realloc(incr_buf, ncap);
            if (!nb) { XFree(prop); reset_sync(); return; }
            incr_buf = nb;
            incr_cap = ncap;
        }
        memcpy(incr_buf + incr_len, prop, (size_t)nitems);
        incr_len += (size_t)nitems;
        sync_deadline = micros() + 2000000ULL;
    } else {
        if (prop) XFree(prop);
        reset_sync();
        return;
    }
    if (prop) XFree(prop);
}

static int pump_x_events(void) {
    int served = 0;
    while (XPending(d)) {
        XEvent ev;
        XNextEvent(d, &ev);
        if (ev.type == SelectionRequest) {
            XSelectionRequestEvent *req = &ev.xselectionrequest;
            XEvent reply = {0};
            reply.xselection = (XSelectionEvent){
                .type = SelectionNotify, .display = d,
                .requestor = req->requestor, .selection = req->selection,
                .target = req->target, .property = None, .time = req->time
            };
            Atom dest = req->property ? req->property : req->target;
            if (clip_expires && clip_data && req->selection == clipboard && req->owner == owner) {
                if (req->target == targets) {
                    Atom list[4];
                    int count = 0;
                    list[count++] = targets;
                    if (clip_kind == 1) {
                        list[count++] = utf8_string;
                        list[count++] = plain_utf8;
                        list[count++] = string_atom;
                    } else if (clip_kind == 2) {
                        list[count++] = uri_list;
                        list[count++] = gnome_files;
                    } else if (clip_kind == 3) {
                        list[count++] = image_png;
                    }
                    XChangeProperty(d, req->requestor, dest, XA_ATOM, 32, PropModeReplace,
                                    (unsigned char *)list, count);
                    reply.xselection.property = dest;
                } else if (clip_kind == 1 && (req->target == utf8_string || req->target == plain_utf8 || req->target == string_atom)) {
                    XChangeProperty(d, req->requestor, dest, req->target, 8, PropModeReplace,
                                    clip_data, (int)clip_len);
                    reply.xselection.property = dest;
                    served = 1;
                } else if (clip_kind == 2 && (req->target == uri_list || req->target == gnome_files)) {
                    const unsigned char *buf = (req->target == gnome_files) ? (const unsigned char *)clip_gnome : clip_data;
                    size_t len = (req->target == gnome_files) ? clip_gnome_len : clip_len;
                    XChangeProperty(d, req->requestor, dest, req->target, 8, PropModeReplace,
                                    buf, (int)len);
                    reply.xselection.property = dest;
                    served = 1;
                } else if (clip_kind == 3 && req->target == image_png) {
                    XChangeProperty(d, req->requestor, dest, req->target, 8, PropModeReplace,
                                    clip_data, (int)clip_len);
                    reply.xselection.property = dest;
                    served = 1;
                }
            }
            XSendEvent(d, req->requestor, False, 0, &reply);
            XFlush(d);
        } else if (ev.type == SelectionNotify) {
            handle_selection_notify(&ev.xselection);
        } else if (ev.type == PropertyNotify) {
            handle_incr_property(&ev.xproperty);
        } else if (has_xfixes && ev.type == xfixes_event_base + XFixesSelectionNotify) {
            XFixesSelectionNotifyEvent *xfev = (XFixesSelectionNotifyEvent *)&ev;
            if (xfev->selection == clipboard && xfev->owner != None && xfev->owner != owner) {
                pending_sync_at = micros() + 30000ULL;
            }
        }
    }
    uint64_t t = micros();
    if (clip_expires && t >= clip_expires) clear_clip();
    if (sync_state != SYNC_IDLE && t >= sync_deadline) reset_sync();
    if (pending_sync_at && t >= pending_sync_at) {
        pending_sync_at = 0;
        start_clip_sync();
    }
    return served;
}

static int serve_paste(const unsigned char *data, size_t len, int kind, uint64_t wait_us) {
    clear_clip();
    clip_data = malloc(len + 1);
    if (!clip_data) return 0;
    memcpy(clip_data, data, len);
    clip_data[len] = 0;
    clip_len = len;
    clip_kind = kind;
    if (kind == 2) {
        clip_gnome = malloc(len + 8);
        if (!clip_gnome) { clear_clip(); return 0; }
        char *to = clip_gnome;
        memcpy(to, "copy\n", 5);
        to += 5;
        for (size_t i = 0; i < len; i++) {
            if (data[i] != '\r') *to++ = (char)data[i];
        }
        if (to > clip_gnome && to[-1] == '\n') to--;
        *to = 0;
        clip_gnome_len = (size_t)(to - clip_gnome);
    }
    clip_expires = micros() + 10000000ULL;
    XSetSelectionOwner(d, clipboard, owner, CurrentTime);
    if (XGetSelectionOwner(d, clipboard) != owner) { clear_clip(); return 0; }
    stroke_mods(XK_v, MOD_CTRL);
    uint64_t until = micros() + wait_us;
    while (!stopping && micros() < until) {
        if (pump_x_events()) return 1;
        struct pollfd fd = {.fd = ConnectionNumber(d), .events = POLLIN};
        poll(&fd, 1, 10);
    }
    return 0;
}

static int paste_text_or_files(char *hex, int files) {
    size_t len = 0;
    if (!decode_hex_payload(hex, files, &len)) return 0;
    if (!files && len == 1 && (unsigned char)hex[0] >= 32 && (unsigned char)hex[0] <= 126) {
        KeySym sym = (unsigned char)hex[0];
        KeyCode code = XKeysymToKeycode(d, sym);
        if (code && (XkbKeycodeToKeysym(d, code, 0, 0) == sym || XkbKeycodeToKeysym(d, code, 0, 1) == sym)) {
            stroke_mods(sym, XkbKeycodeToKeysym(d, code, 0, 0) == sym ? 0 : MOD_SHIFT);
            return 1;
        }
    }
    return serve_paste((const unsigned char *)hex, len, files ? 2 : 1, 900000ULL);
}

static int paste_png(const unsigned char *png, size_t len) {
    if (!valid_png(png, len)) return 0;
    return serve_paste(png, len, 3, 1500000ULL);
}

static void mark_active(void) {
    active_until = micros() + 1500000ULL;
    fast_capture = 1;
}

static void handle_command(char *s) {
    unsigned eid = 0;
    int end = 0;
    if (sscanf(s, "%u %n", &eid, &end) != 1 || !end || !s[end]) return;
    s += end;
    if (!strcmp(s, "Q")) { stopping = 1; return; }
    if (!strcmp(s, "P")) { home_flags = 0; edit_status = 0; event_id = eid; return; }
    if (!strcmp(s, "B")) { begin_demo(); home_flags = 0; edit_status = 0; event_id = eid; return; }
    if (!strncmp(s, "RO ", 3)) {
        int val = -1;
        if (sscanf(s + 3, "%d", &val) == 1 && (val == 0 || val == 1)) {
            if (val && !readonly_mode) release_all_buttons();
            readonly_mode = val;
            home_flags = 0; edit_status = 0; event_id = eid;
        }
        return;
    }
    if (readonly_mode || demo) return;
    if (request_id) return;

    if (!strcmp(s, "H")) {
        requested = request_main();
        request_id = eid;
        home_flags = 0;
        deadline = micros() + 1000000ULL;
        mark_active();
        return;
    }
    if (!strncmp(s, "FIT ", 4)) {
        int maximize = -1;
        if (sscanf(s + 4, "%d", &maximize) == 1 && (maximize == 0 || maximize == 1)) {
            int ok = request_fit(maximize);
            home_flags = ok ? FLAG_MAIN_OK : FLAG_MAIN_FAIL;
            edit_status = 0;
            event_id = eid;
            mark_active();
        }
        return;
    }
    if (!strncmp(s, "C ", 2)) {
        int ok = 0;
        if (!strcmp(s + 2, "copy")) { stroke_mods(XK_c, MOD_CTRL); ok = 1; }
        else if (!strcmp(s + 2, "cut")) { stroke_mods(XK_x, MOD_CTRL); ok = 1; }
        if (ok) {
            pending_sync_at = micros() + 80000ULL;
            mark_active();
        }
        home_flags = 0;
        edit_status = ok ? FLAG_INPUT_OK : FLAG_INPUT_FAIL;
        event_id = eid;
        return;
    }
    if (s[0] == 'K' && s[1] == ' ') {
        int ok = edit_key(s + 2);
        home_flags = 0;
        edit_status = ok ? FLAG_INPUT_OK : FLAG_INPUT_FAIL;
        event_id = eid;
        if (ok) mark_active();
        return;
    }
    if ((s[0] == 'U' || s[0] == 'F') && s[1] == ' ') {
        int ok = paste_text_or_files(s + 2, s[0] == 'F');
        home_flags = 0;
        edit_status = ok ? FLAG_INPUT_OK : FLAG_INPUT_FAIL;
        event_id = eid;
        if (ok) mark_active();
        return;
    }
    if (!strncmp(s, "MD ", 3)) {
        int x, y, btn;
        if (sscanf(s + 3, "%d %d %d", &x, &y, &btn) == 3 &&
            x >= 0 && y >= 0 && x < W && y < H && btn >= 1 && btn <= 3) {
            pointer_button(x, y, (unsigned)btn, 1);
            home_flags = 0; edit_status = 0; event_id = eid;
            mark_active();
        }
        return;
    }
    if (!strncmp(s, "MU ", 3)) {
        int x, y, btn;
        if (sscanf(s + 3, "%d %d %d", &x, &y, &btn) == 3 && btn >= 1 && btn <= 3) {
            pointer_button(x, y, (unsigned)btn, 0);
            home_flags = 0; edit_status = 0; event_id = eid;
            mark_active();
        }
        return;
    }
    if (s[0] == 'M' && s[1] == ' ') {
        int x, y, z = 0;
        if (sscanf(s + 2, "%d %d %d", &x, &y, &z) >= 2 && x >= 0 && y >= 0 && x < W && y < H) {
            pointer_move(x, y);
            home_flags = 0; edit_status = 0; event_id = eid;
            mark_active();
        }
        return;
    }
    if (s[0] == 'L' && s[1] == ' ') {
        int x, y, z = 0;
        if (sscanf(s + 2, "%d %d %d", &x, &y, &z) >= 2 && x >= 0 && y >= 0 && x < W && y < H) {
            pointer_click(x, y, 1, 1);
            home_flags = 0; edit_status = 0; event_id = eid;
            mark_active();
        }
        return;
    }
    if (s[0] == 'W' && s[1] == ' ') {
        int x, y, a, b;
        int matched = sscanf(s + 2, "%d %d %d %d", &x, &y, &a, &b);
        if (matched >= 3 && x >= 0 && y >= 0 && x < W && y < H) {
            int dx = (matched == 4) ? a : 0;
            int dy = (matched == 4) ? b : a;
            if (dx >= -12 && dx <= 12 && dy >= -12 && dy <= 12 && (dx || dy)) {
                XTestFakeMotionEvent(d, DefaultScreen(d), x, y, CurrentTime);
                if (dy) {
                    unsigned vbtn = dy > 0 ? 4 : 5;
                    int cnt = abs(dy);
                    for (int i = 0; i < cnt; i++) {
                        XTestFakeButtonEvent(d, vbtn, True, CurrentTime);
                        XTestFakeButtonEvent(d, vbtn, False, CurrentTime);
                    }
                }
                if (dx) {
                    unsigned hbtn = dx > 0 ? 6 : 7;
                    int cnt = abs(dx);
                    for (int i = 0; i < cnt; i++) {
                        XTestFakeButtonEvent(d, hbtn, True, CurrentTime);
                        XTestFakeButtonEvent(d, hbtn, False, CurrentTime);
                    }
                }
                XFlush(d);
                home_flags = 0; edit_status = 0; event_id = eid;
                mark_active();
            }
        }
        return;
    }
}

// Stdin protocol state machine: line commands + binary image payload "<eid> I <len>\n<bytes>"
static char *cmd_line;
static size_t cmd_used;
static unsigned char *bin_buf;
static size_t bin_need, bin_got;
static uint32_t bin_eid;
static int bin_drop;

static void dispatch_line(void) {
    cmd_line[cmd_used] = 0;
    unsigned eid = 0;
    unsigned long len = 0;
    char extra = 0;
    if (sscanf(cmd_line, "%u I %lu%c", &eid, &len, &extra) == 2 && len > 0 && len <= MAX_IMAGE_BYTES) {
        bin_eid = eid;
        bin_need = (size_t)len;
        bin_got = 0;
        bin_drop = (readonly_mode || demo || request_id) ? 1 : 0;
        if (!bin_drop) {
            bin_buf = malloc(bin_need);
            if (!bin_buf) bin_drop = 1;
        }
        cmd_used = 0;
        return;
    }
    handle_command(cmd_line);
    cmd_used = 0;
}

static int poll_commands(int delay_ms) {
    pump_x_events();
    struct pollfd fds[2] = {
        {.fd = STDIN_FILENO, .events = POLLIN},
        {.fd = ConnectionNumber(d), .events = POLLIN}
    };
    int count = poll(fds, 2, delay_ms);
    if (count < 0) return errno == EINTR;
    if (count == 0) { pump_x_events(); return 1; }
    if (fds[1].revents & POLLIN) pump_x_events();
    if (!(fds[0].revents & (POLLIN | POLLHUP | POLLERR))) return 1;

    unsigned char buf[4096];
    ssize_t n = read(STDIN_FILENO, buf, sizeof buf);
    if (n <= 0) return 0;

    size_t i = 0;
    while (i < (size_t)n) {
        if (bin_need > 0) {
            size_t take = bin_need - bin_got;
            if (take > (size_t)n - i) take = (size_t)n - i;
            if (!bin_drop && bin_buf) memcpy(bin_buf + bin_got, buf + i, take);
            bin_got += take;
            i += take;
            if (bin_got == bin_need) {
                if (!bin_drop && bin_buf && !readonly_mode && !demo) {
                    int ok = paste_png(bin_buf, bin_need);
                    home_flags = 0;
                    edit_status = ok ? FLAG_INPUT_OK : FLAG_INPUT_FAIL;
                    event_id = bin_eid;
                    if (ok) mark_active();
                }
                free(bin_buf);
                bin_buf = NULL;
                bin_need = bin_got = 0;
                bin_drop = 0;
            }
            continue;
        }
        unsigned char c = buf[i++];
        if (c == '\n') {
            dispatch_line();
        } else if (c != 0 && cmd_used < MAX_LINE_BYTES - 1) {
            cmd_line[cmd_used++] = (char)c;
        } else {
            return 0;
        }
    }
    return 1;
}

static int send_video_frame(XImage *im, JSAMPROW *rows, int changed, unsigned seq, uint32_t flags) {
    uint32_t dims = ((uint32_t)W << 16) | (uint32_t)H;
    if (!changed) {
        return send_packet(PKT_FRAME, flags, seq, event_id, dims, NULL, 0);
    }
    struct jpeg_compress_struct enc;
    struct jpeg_error_mgr err;
    enc.err = jpeg_std_error(&err);
    jpeg_create_compress(&enc);
    unsigned char *buf = NULL;
    unsigned long size = 0;
    jpeg_mem_dest(&enc, &buf, &size);
    enc.image_width = (JDIMENSION)W;
    enc.image_height = (JDIMENSION)H;
    enc.input_components = 4;
    enc.in_color_space = JCS_EXT_BGRX;
    jpeg_set_defaults(&enc);
    enc.comp_info[0].h_samp_factor = 1;
    enc.comp_info[0].v_samp_factor = 1;
    jpeg_set_quality(&enc, 93, TRUE);
    jpeg_start_compress(&enc, TRUE);
    for (int y = 0; y < H; y++)
        rows[y] = (unsigned char *)im->data + (size_t)im->bytes_per_line * (size_t)y;
    while (enc.next_scanline < (JDIMENSION)H) {
        jpeg_write_scanlines(&enc, &rows[enc.next_scanline], (JDIMENSION)H - enc.next_scanline);
    }
    jpeg_finish_compress(&enc);
    jpeg_destroy_compress(&enc);
    if (!size || size > MAX_IMAGE_BYTES) { free(buf); return 0; }
    int ok = send_packet(PKT_FRAME, flags, seq, event_id, dims, buf, (size_t)size);
    free(buf);
    return ok;
}

int main(int argc, char **argv) {
    readonly_mode = 0;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--readonly") || !strcmp(argv[i], "--view")) readonly_mode = 1;
        else if (!strcmp(argv[i], "--interactive") || !strcmp(argv[i], "--personal")) readonly_mode = 0;
    }
    signal(SIGPIPE, SIG_IGN);
    signal(SIGTERM, on_signal);
    signal(SIGINT, on_signal);

    if (!(d = XOpenDisplay(":78"))) return 2;
    previous_error = XSetErrorHandler(x_error);
    root = DefaultRootWindow(d);

    atom_active = XInternAtom(d, "_NET_ACTIVE_WINDOW", False);
    atom_wm_name = XInternAtom(d, "_NET_WM_NAME", False);
    atom_client_list = XInternAtom(d, "_NET_CLIENT_LIST", False);
    atom_wm_state = XInternAtom(d, "_NET_WM_STATE", False);
    atom_max_horz = XInternAtom(d, "_NET_WM_STATE_MAXIMIZED_HORZ", False);
    atom_max_vert = XInternAtom(d, "_NET_WM_STATE_MAXIMIZED_VERT", False);

    clipboard = XInternAtom(d, "CLIPBOARD", False);
    targets = XInternAtom(d, "TARGETS", False);
    utf8_string = XInternAtom(d, "UTF8_STRING", False);
    plain_utf8 = XInternAtom(d, "text/plain;charset=utf-8", False);
    string_atom = XA_STRING;
    uri_list = XInternAtom(d, "text/uri-list", False);
    gnome_files = XInternAtom(d, "x-special/gnome-copied-files", False);
    image_png = XInternAtom(d, "image/png", False);
    atom_incr = XInternAtom(d, "INCR", False);
    prop_clip = XInternAtom(d, "WXLIVE_CLIP", False);

    owner = XCreateSimpleWindow(d, root, 0, 0, 1, 1, 0, 0, 0);
    clip_req = XCreateSimpleWindow(d, root, 0, 0, 1, 1, 0, 0, 0);
    XSelectInput(d, clip_req, PropertyChangeMask);
    int xfixes_err = 0;
    has_xfixes = XFixesQueryExtension(d, &xfixes_event_base, &xfixes_err);
    if (has_xfixes) {
        XFixesSelectSelectionInput(d, root, clipboard, XFixesSetSelectionOwnerNotifyMask);
    }

    int screen = DefaultScreen(d);
    W = DisplayWidth(d, screen);
    H = DisplayHeight(d, screen);
    if (W < 320 || W > 4096 || H < 240 || H > 4096 || !XShmQueryExtension(d)) return 3;

    XShmSegmentInfo si = {0};
    XImage *im = XShmCreateImage(d, DefaultVisual(d, screen), (unsigned)DefaultDepth(d, screen),
                                 ZPixmap, NULL, &si, (unsigned)W, (unsigned)H);
    if (!im || im->bits_per_pixel != 32 || im->byte_order != LSBFirst || im->red_mask != 0xff0000) return 4;

    size_t bytes = (size_t)im->bytes_per_line * (size_t)H;
    unsigned char *prev = malloc(bytes);
    JSAMPROW *rows = malloc((size_t)H * sizeof(*rows));
    cmd_line = malloc(MAX_LINE_BYTES);
    if (!prev || !rows || !cmd_line) return 5;

    si.shmid = shmget(IPC_PRIVATE, bytes, IPC_CREAT | 0600);
    if (si.shmid < 0) return 6;
    si.shmaddr = im->data = shmat(si.shmid, NULL, 0);
    si.readOnly = False;
    int attached = si.shmaddr != (void *)-1 && XShmAttach(d, &si);
    XSync(d, False);
    shmctl(si.shmid, IPC_RMID, NULL);
    if (!attached) return 7;

    unsigned last_event = 0;
    uint64_t next = micros(), last_sent = 0;
    active_until = next + 2000000ULL;

    while (!stopping) {
        uint64_t t = micros();
        if (fast_capture) {
            fast_capture = 0;
            uint64_t soon = t + 4000ULL;
            if (soon < next) next = soon;
        }
        if (t < next) {
            int wait_ms = (int)((next - t + 999ULL) / 1000ULL);
            if (wait_ms > 50) wait_ms = 50;
            if (!poll_commands(wait_ms)) break;
            continue;
        }
        if (!poll_commands(0) || stopping) break;
        t = micros();
        uint64_t interval = (t < active_until || demo) ? 16666ULL : 66666ULL;
        next = t + interval;

        advance_demo();
        check_main();
        if (!XShmGetImage(d, root, im, 0, 0, AllPlanes)) break;
        int changed = !seq_num || memcmp(prev, im->data, bytes) != 0;
        if (changed) active_until = t + 1500000ULL;
        if (!changed && last_event == event_id && t - last_sent < 1000000ULL) continue;
        if (changed) memcpy(prev, im->data, bytes);

        uint32_t flags = (changed ? FLAG_CHANGED : 0u) |
                         (demo ? FLAG_MOVED : 0u) |
                         FLAG_V5 |
                         home_flags |
                         edit_status |
                         (readonly_mode ? FLAG_READONLY : 0u);
        if (!send_video_frame(im, rows, changed, ++seq_num, flags)) break;
        last_sent = t;
        last_event = event_id;
        home_flags = 0;
        edit_status = 0;
    }

    stop_demo();
    release_all_buttons();
    clear_clip();
    reset_sync();
    free(bin_buf);
    free(cmd_line);
    free(rows);
    XShmDetach(d, &si);
    XSync(d, False);
    XDestroyImage(im);
    shmdt(si.shmaddr);
    free(prev);
    XCloseDisplay(d);
    return 0;
}
