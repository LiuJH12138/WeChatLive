// Test the actual input bridge in a separate, offline X server.
// No WeChat process is running in this test container.
#define _POSIX_C_SOURCE 200809L
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/Xatom.h>
#include <X11/keysym.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <sys/wait.h>
#include <time.h>
#include <string.h>
#include <assert.h>

static Display *display;
static Window mock;
static void settle(void) {
    struct timespec t = {0, 250000000};
    nanosleep(&t,NULL);
    XSync(display,False);
}
static void check(int interactive) {
    int in[2];
    assert(pipe(in)==0);
    pid_t child=fork();
    assert(child>=0);
    if(!child) {
        dup2(in[0],0);
        close(in[0]); close(in[1]);
        if(!freopen("/dev/null","wb",stdout)) _exit(2);
        execl("/build/wxpipe","wxpipe",interactive ? "--interactive" : NULL,(char*)NULL);
        _exit(2);
    }
    close(in[0]);
    settle();
    // The final two clicks are outside the client or in the reserved lower right.
    dprintf(in[1],"1 L 125 111 0\n2 W 125 111 2\n3 L 985 710 0\n4 L 850 590 0\n5 T 测试2468\n");
    settle(); settle();
    int clicks=0, wheels=0, paste=0;
    while(XPending(display)){
        XEvent e;
        XNextEvent(display,&e);
        if(e.type==ButtonPress){
            assert(e.xbutton.x==105 && e.xbutton.y==91);
            if(e.xbutton.button==1)clicks++;
            else if(e.xbutton.button==4)wheels++;
            else assert(0);
        }
        if(e.type==KeyPress) {
            KeySym key=XLookupKeysym(&e.xkey,0);
            assert(key==XK_Control_L || key==XK_v);
            if(key==XK_v && (e.xkey.state&ControlMask))paste++;
        }
    }
    if(interactive) {
        FILE *clip=popen("xclip -selection clipboard -out -target UTF8_STRING","r");
        char buf[64]={0};
        assert(clip && fgets(buf,sizeof buf,clip) && !strcmp(buf,"测试2468"));
        assert(pclose(clip)==0);
    }
    dprintf(in[1],"6 Q\n");
    close(in[1]);
    int status;
    assert(waitpid(child,&status,0)==child && status==0);
    printf("mode=%s clicks=%d wheel=%d paste=%d\n",interactive?"interactive":"view",clicks,wheels,paste);
    assert(clicks==interactive && wheels==interactive*2 && paste==interactive);
}
int main(void){
    alarm(15);
    display=XOpenDisplay(":78");
    assert(display);
    Window root=DefaultRootWindow(display);
    mock=XCreateSimpleWindow(display,root,20,20,880,600,0,0,0xdddddd);
    XClassHint class={"mock","WeChat"};
    XSetClassHint(display,mock,&class);
    XSelectInput(display,mock,ButtonPressMask|KeyPressMask);
    XMapWindow(display,mock);
    XSetInputFocus(display,mock,RevertToParent,CurrentTime);
    XChangeProperty(display,root,XInternAtom(display,"_NET_ACTIVE_WINDOW",False),XA_WINDOW,32,PropModeReplace,(unsigned char*)&mock,1);
    XSync(display,False);
    setbuf(stdout,NULL);
    check(0);
    check(1);
    XCloseDisplay(display);
    return 0;
}
