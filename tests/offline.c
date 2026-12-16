// Test the WXL5 native input & bidirectional clipboard bridge in an offline X server.
#define _POSIX_C_SOURCE 200809L
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/Xatom.h>
#include <X11/keysym.h>
#include <assert.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static Display *display;
static Window mock;

static void settle(void) {
    struct timespec t = {0, 200000000};
    nanosleep(&t, NULL);
    XSync(display, False);
}

static void check_mouse_and_scroll(void) {
    int in[2];
    assert(pipe(in) == 0);
    pid_t child = fork();
    assert(child >= 0);
    if (!child) {
        dup2(in[0], 0);
        close(in[0]); close(in[1]);
        if (!freopen("/dev/null", "wb", stdout)) _exit(2);
        execl("/build/wxpipe", "wxpipe", (char *)NULL);
        _exit(2);
    }
    close(in[0]);
    settle();
    // Drag left button (down -> move -> up), right click, vertical + horizontal scroll, bottom-right click allowed!
    dprintf(in[1],
            "1 MD 120 110 1\n"
            "2 M 220 140 0\n"
            "3 MU 220 140 1\n"
            "4 MD 300 200 3\n"
            "5 MU 300 200 3\n"
            "6 W 120 110 -2 3\n"
            "7 L 850 590 0\n");
    settle();
    int left_down = 0, left_up = 0, right_down = 0, right_up = 0, drag_motion = 0;
    int wheel_up = 0, wheel_right = 0, corner_click = 0;
    while (XPending(display)) {
        XEvent e;
        XNextEvent(display, &e);
        if (e.type == ButtonPress) {
            if (e.xbutton.button == 1) {
                if (e.xbutton.x > 700) corner_click++;
                else left_down++;
            } else if (e.xbutton.button == 3) right_down++;
            else if (e.xbutton.button == 4) wheel_up++;
            else if (e.xbutton.button == 7) wheel_right++;
        } else if (e.type == ButtonRelease) {
            if (e.xbutton.button == 1 && e.xbutton.x < 700) left_up++;
            else if (e.xbutton.button == 3) right_up++;
        } else if (e.type == MotionNotify && (e.xmotion.state & Button1Mask)) {
            drag_motion++;
        }
    }
    printf("mouse: ldown=%d lup=%d drag=%d rdown=%d rup=%d wup=%d wright=%d corner=%d\n",
           left_down, left_up, drag_motion, right_down, right_up, wheel_up, wheel_right, corner_click);
    assert(left_down == 1 && left_up == 1 && drag_motion >= 1);
    assert(right_down == 1 && right_up == 1);
    assert(wheel_up == 3 && wheel_right == 2 && corner_click == 1);

    // Live read-only toggle: hold button 1, enable RO 1 -> button must auto-release and subsequent clicks blocked
    dprintf(in[1], "8 MD 120 110 1\n9 RO 1\n10 L 150 150 0\n11 K return\n");
    settle();
    int ro_press = 0, ro_release = 0, ro_keys = 0;
    while (XPending(display)) {
        XEvent e;
        XNextEvent(display, &e);
        if (e.type == ButtonPress && e.xbutton.button == 1) ro_press++;
        if (e.type == ButtonRelease && e.xbutton.button == 1) ro_release++;
        if (e.type == KeyPress) ro_keys++;
    }
    printf("ro-toggle: press=%d release=%d keys=%d\n", ro_press, ro_release, ro_keys);
    assert(ro_press == 1 && ro_release == 1 && ro_keys == 0);

    // Unlock RO 0 -> interaction resumes
    dprintf(in[1], "12 RO 0\n13 L 150 150 0\n");
    settle();
    int resumed = 0;
    while (XPending(display)) {
        XEvent e;
        XNextEvent(display, &e);
        if (e.type == ButtonPress && e.xbutton.button == 1) resumed++;
    }
    assert(resumed == 1);

    dprintf(in[1], "14 Q\n");
    close(in[1]);
    int status;
    assert(waitpid(child, &status, 0) == child && status == 0);
    printf("PASS mouse drag, right click, dual-axis scroll, corner click, live RO toggle\n");
}

static void check_keys_and_pastes(void) {
    int in[2];
    assert(pipe(in) == 0);
    pid_t child = fork();
    assert(child >= 0);
    if (!child) {
        dup2(in[0], 0);
        close(in[0]); close(in[1]);
        if (!freopen("/dev/null", "wb", stdout)) _exit(2);
        execl("/build/wxpipe", "wxpipe", (char *)NULL);
        _exit(2);
    }
    close(in[0]);
    settle();

    dprintf(in[1], "1 U 41\n2 K back\n3 K return\n4 K tab\n5 K find\n6 K redo\n7 K lineBack\n");
    settle();
    int letter = 0, back = 0, ret = 0, tab = 0, find = 0, redo = 0, home = 0;
    while (XPending(display)) {
        XEvent e;
        XNextEvent(display, &e);
        if (e.type != KeyPress) continue;
        KeySym sym = XLookupKeysym(&e.xkey, 0);
        if (sym == XK_a && (e.xkey.state & ShiftMask)) letter++;
        else if (sym == XK_BackSpace) back++;
        else if (sym == XK_Return) ret++;
        else if (sym == XK_Tab) tab++;
        else if (sym == XK_f && (e.xkey.state & ControlMask)) find++;
        else if (sym == XK_z && (e.xkey.state & ControlMask) && (e.xkey.state & ShiftMask)) redo++;
        else if (sym == XK_Home && (e.xkey.state & ShiftMask)) home++;
    }
    printf("keys: A=%d back=%d ret=%d tab=%d find=%d redo=%d lineHome=%d\n",
           letter, back, ret, tab, find, redo, home);
    assert(letter == 1 && back == 2 && ret == 1 && tab == 1 && find == 1 && redo == 1 && home == 1);

    // UTF-8 multiline paste & File URI paste
    const char *values[] = {
        "测试\n下一行",
        "file:///home/wechat/Downloads/WeChatLive/1234567890abcdef1234567890abcdef/test%20a.csv\r\n"
    };
    for (int j = 0; j < 2; j++) {
        char line[512];
        int n = snprintf(line, sizeof line, "10 %c ", j ? 'F' : 'U');
        for (const unsigned char *p = (const unsigned char *)values[j]; *p; p++)
            n += snprintf(line + n, sizeof line - (size_t)n, "%02x", *p);
        dprintf(in[1], "%s\n", line);
        settle();
        int paste = 0;
        while (XPending(display)) {
            XEvent e; XNextEvent(display, &e);
            if (e.type == KeyPress && XLookupKeysym(&e.xkey, 0) == XK_v && (e.xkey.state & ControlMask))
                paste++;
        }
        assert(paste == 1);
        FILE *f = popen(j ? "xclip -selection clipboard -out -target text/uri-list"
                          : "xclip -selection clipboard -out -target UTF8_STRING", "r");
        char data[512] = {0};
        assert(f && fread(data, 1, sizeof data, f) == strlen(values[j]) && !strcmp(data, values[j]));
        assert(pclose(f) == 0);
    }

    // Direct PNG binary image paste
    static const unsigned char fake_png[16] = {
        0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n',
        0x00, 0x00, 0x00, 0x00, 'I', 'E', 'N', 'D'
    };
    dprintf(in[1], "20 I %zu\n", sizeof fake_png);
    assert(write(in[1], fake_png, sizeof fake_png) == (ssize_t)sizeof fake_png);
    settle();
    int img_paste = 0;
    while (XPending(display)) {
        XEvent e; XNextEvent(display, &e);
        if (e.type == KeyPress && XLookupKeysym(&e.xkey, 0) == XK_v && (e.xkey.state & ControlMask))
            img_paste++;
    }
    assert(img_paste == 1);
    FILE *pf = popen("xclip -selection clipboard -out -target image/png", "r");
    unsigned char pbuf[32] = {0};
    assert(pf && fread(pbuf, 1, sizeof pbuf, pf) == sizeof fake_png && memcmp(pbuf, fake_png, sizeof fake_png) == 0);
    assert(pclose(pf) == 0);

    dprintf(in[1], "99 Q\n");
    close(in[1]);
    int status;
    assert(waitpid(child, &status, 0) == child && status == 0);
    printf("PASS shortcuts, multiline text, file URIs and direct PNG image paste\n");
}

static int read_exact(int fd, void *buf, size_t len, int timeout_ms) {
    unsigned char *p = buf;
    while (len) {
        struct pollfd pfd = {.fd = fd, .events = POLLIN};
        if (poll(&pfd, 1, timeout_ms) <= 0) return 0;
        ssize_t n = read(fd, p, len);
        if (n <= 0) return 0;
        p += n;
        len -= (size_t)n;
    }
    return 1;
}

static void check_clipboard_sync_to_mac(void) {
    int in[2], out[2];
    assert(pipe(in) == 0 && pipe(out) == 0);
    pid_t child = fork();
    assert(child >= 0);
    if (!child) {
        dup2(in[0], 0);
        dup2(out[1], 1);
        close(in[0]); close(in[1]); close(out[0]); close(out[1]);
        execl("/build/wxpipe", "wxpipe", (char *)NULL);
        _exit(2);
    }
    close(in[0]); close(out[1]);

    // Read initial video frame first
    uint32_t hdr[6];
    assert(read_exact(out[0], hdr, sizeof hdr, 3000));
    assert(hdr[0] == 0x35584c57u && hdr[1] > 0 && hdr[5] == ((1120u << 16) | 736u));
    unsigned char *skip = malloc(hdr[1]);
    assert(skip && read_exact(out[0], skip, hdr[1], 3000));
    free(skip);

    // Have a foreign X client (xclip) put UTF-8 text into CLIPBOARD -> wxpipe must auto-sync via XFixes!
    FILE *xc = popen("xclip -selection clipboard -in -target UTF8_STRING -loops 1", "w");
    assert(xc);
    const char *msg = "来自Linux微信的复制内容";
    assert(fwrite(msg, 1, strlen(msg), xc) == strlen(msg));
    // Close write end in background? xclip -loops 1 waits until read once; flush and close pipe after reading frame!
    fflush(xc);
    // Use a forked writer so pclose doesn't block us from reading stdout
    pclose(xc); // wait - xclip -in forks a background holder to serve -loops 1!
    int got_clip = 0;
    for (int iter = 0; iter < 40 && !got_clip; iter++) {
        if (!read_exact(out[0], hdr, sizeof hdr, 500)) break;
        assert(hdr[0] == 0x35584c57u);
        uint32_t kind = (hdr[4] >> 8) & 0xffu;
        unsigned char *payload = hdr[1] ? malloc(hdr[1] + 1) : NULL;
        if (hdr[1]) {
            assert(payload && read_exact(out[0], payload, hdr[1], 2000));
            payload[hdr[1]] = 0;
        }
        if (kind == 1) {
            assert(hdr[1] == strlen(msg) && memcmp(payload, msg, hdr[1]) == 0);
            got_clip = 1;
        }
        free(payload);
    }
    assert(got_clip);

    dprintf(in[1], "5 Q\n");
    close(in[1]);
    close(out[0]);
    int status;
    assert(waitpid(child, &status, 0) == child && status == 0);
    printf("PASS bidirectional XFixes clipboard sync (Linux -> Mac UTF-8)\n");
}

static int foreground(Window root, Window target) {
    Atom type; int format; unsigned long n, after; unsigned char *data = NULL;
    int ok = XGetWindowProperty(display, root, XInternAtom(display, "_NET_ACTIVE_WINDOW", False),
                                0, 1, False, XA_WINDOW, &type, &format, &n, &after, &data) == Success &&
             n == 1 && format == 32 && *(Window *)data == target;
    if (data) XFree(data);
    return ok;
}

static void wait_mapped(Window w) {
    XWindowAttributes a;
    for (int i = 0; i < 32; i++) {
        if (XGetWindowAttributes(display, w, &a) && a.map_state == IsViewable) return;
        settle();
    }
    assert(!"Openbox did not map the test window");
}

static void with_openbox(Window root) {
    XClassHint client = {"wechat", "wechat"};
    XClassHint browser = {"com.tencent.wechatappex", "WeChatAppEx"};
    Window main_window = XCreateSimpleWindow(display, root, 119, 47, 881, 641, 0, 0, 0);
    XSetClassHint(display, main_window, &client);
    XChangeProperty(display, main_window, XInternAtom(display, "_NET_WM_NAME", False),
                    XInternAtom(display, "UTF8_STRING", False), 8, PropModeReplace, (unsigned char *)"Weixin", 6);
    XMapWindow(display, main_window);
    wait_mapped(main_window);
    Window cover = XCreateSimpleWindow(display, root, 99, 49, 922, 638, 0, 0, 0);
    XSetClassHint(display, cover, &browser);
    XStoreName(display, cover, "WeChat");
    XMapWindow(display, cover);
    wait_mapped(cover);
    XRaiseWindow(display, cover);
    XSetInputFocus(display, cover, RevertToParent, CurrentTime);
    XFlush(display);
    settle();
    assert(foreground(root, cover));

    int in[2];
    assert(pipe(in) == 0);
    pid_t child = fork();
    assert(child >= 0);
    if (!child) {
        dup2(in[0], 0); close(in[0]); close(in[1]);
        if (!freopen("/dev/null", "wb", stdout)) _exit(2);
        execl("/build/wxpipe", "wxpipe", (char *)NULL);
        _exit(2);
    }
    close(in[0]);

    for (int i = 1; i <= 2; i++) {
        if (i == 2) {
            assert(XIconifyWindow(display, main_window, DefaultScreen(display)));
            XFlush(display);
            settle();
            assert(foreground(root, cover));
        }
        dprintf(in[1], "%d H\n", i);
        for (int j = 0; j < 10 && !foreground(root, main_window); j++) settle();
        assert(foreground(root, main_window));
        XWindowAttributes a;
        assert(XGetWindowAttributes(display, cover, &a) && a.map_state == IsViewable);
        printf("openbox restored %s main window, browser preserved\n", i == 1 ? "covered" : "minimized");
    }

    // FIT 1 maximizes main window to fill desktop; FIT 0 restores original size
    dprintf(in[1], "3 FIT 1\n");
    XWindowAttributes a = {0};
    for (int j = 0; j < 10; j++) {
        settle();
        XGetWindowAttributes(display, main_window, &a);
        if (a.width >= 1100 && a.height >= 700) break;
    }
    printf("openbox FIT 1 geometry=%dx%d\n", a.width, a.height);
    assert(a.width >= 1100 && a.height >= 700);

    dprintf(in[1], "4 FIT 0\n");
    for (int j = 0; j < 10; j++) {
        settle();
        XGetWindowAttributes(display, main_window, &a);
        if (a.width < 1000) break;
    }
    printf("openbox FIT 0 geometry=%dx%d\n", a.width, a.height);
    assert(a.width < 1000);

    dprintf(in[1], "5 Q\n");
    close(in[1]);
    int status;
    assert(waitpid(child, &status, 0) == child && status == 0);
}

int main(void) {
    alarm(60);
    display = XOpenDisplay(":78");
    assert(display);
    Window root = DefaultRootWindow(display);
    setbuf(stdout, NULL);
    if (getenv("TEST_OPENBOX")) {
        with_openbox(root);
        XCloseDisplay(display);
        return 0;
    }
    mock = XCreateSimpleWindow(display, root, 20, 20, 880, 600, 0, 0, 0xdddddd);
    XClassHint cls = {"mock", "WeChat"};
    XSetClassHint(display, mock, &cls);
    XSelectInput(display, mock, ButtonPressMask | ButtonReleaseMask | Button1MotionMask | KeyPressMask);
    XMapWindow(display, mock);
    XSetInputFocus(display, mock, RevertToParent, CurrentTime);
    XChangeProperty(display, root, XInternAtom(display, "_NET_ACTIVE_WINDOW", False), XA_WINDOW, 32,
                    PropModeReplace, (unsigned char *)&mock, 1);
    XSync(display, False);

    check_mouse_and_scroll();
    check_keys_and_pastes();
    check_clipboard_sync_to_mac();
    XCloseDisplay(display);
    return 0;
}
