// Synthetic X server only. Benchmark must only move a centered 280x380 login window,
// and --readonly must reject all input events.
#define _POSIX_C_SOURCE 200809L
#include <X11/Xlib.h>
#include <X11/Xatom.h>
#include <X11/Xutil.h>
#include <assert.h>
#include <stdio.h>
#include <unistd.h>
#include <sys/wait.h>
#include <time.h>

static int probe_window(int login) {
    alarm(10);
    Display *d = XOpenDisplay(":78");
    assert(d);
    Window root = DefaultRootWindow(d);
    int x = login ? 420 : 310;
    Window w = XCreateSimpleWindow(d, root, x, login ? 178 : 118, login ? 280 : 500, login ? 380 : 500, 0, 0, 0);
    XClassHint hint = {"wechat", "wechat"};
    XSetClassHint(d, w, &hint);
    XStoreName(d, w, "Weixin");
    XSelectInput(d, w, ButtonPressMask | KeyPressMask | StructureNotifyMask);
    XMapWindow(d, w);
    XChangeProperty(d, root, XInternAtom(d, "_NET_ACTIVE_WINDOW", False), XA_WINDOW,
                    32, PropModeReplace, (unsigned char *)&w, 1);
    XSync(d, True);
    int fds[2];
    assert(pipe(fds) == 0);
    pid_t pid = fork();
    assert(pid >= 0);
    if (pid == 0) {
        dup2(fds[0], 0); close(fds[0]); close(fds[1]);
        if (!freopen("/dev/null", "wb", stdout)) _exit(2);
        execl("/build/wxpipe", "wxpipe", "--readonly", (char *)NULL);
        _exit(2);
    }
    close(fds[0]);
    if (login) dprintf(fds[1], "3 B\n");
    else dprintf(fds[1], "1 L 365 181 0\n2 K return\n3 B\n");
    struct timespec t = {0, 450000000};
    nanosleep(&t, NULL);
    dprintf(fds[1], "4 Q\n");
    close(fds[1]);
    int status;
    assert(waitpid(pid, &status, 0) == pid && status == 0);
    XSync(d, False);
    int clicks = 0, keys = 0, moved = 0;
    while (XPending(d)) {
        XEvent e;
        XNextEvent(d, &e);
        if (e.type == ButtonPress) clicks++;
        if (e.type == KeyPress) keys++;
        if (e.type == ConfigureNotify && e.xconfigure.x != x) moved++;
    }
    if (login) {
        XWindowAttributes a;
        assert(XGetWindowAttributes(d, w, &a) && a.x == 420 && a.y == 178);
        printf("centered mock login: moved=%d, restored=true\n", moved);
        XCloseDisplay(d);
        return moved == 0;
    }
    printf("readonly guard: clicks=%d keys=%d benchmark moves=%d\n", clicks, keys, moved);
    XCloseDisplay(d);
    return !(clicks == 0 && keys == 0 && moved == 0);
}

int main(void) {
    setbuf(stdout, NULL);
    int failed = probe_window(0);
    return probe_window(1) || failed;
}
