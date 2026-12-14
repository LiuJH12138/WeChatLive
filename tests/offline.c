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
// A separate browser covers the main client. Exercise the actual wire format
// and record only pointer/key events and window-manager requests.
static void navigation(int interactive, int browser, int duplicate) {
    Window root=DefaultRootWindow(display);
    Window cover=XCreateSimpleWindow(display,root,10,10,920,638,0,0,0xaaaaaa);
    XClassHint hint={browser ? "com.tencent.wechatappex" : "other","WeChatAppEx"};
    XSetClassHint(display,cover,&hint);
    XSelectInput(display,cover,ButtonPressMask|KeyPressMask);
    XMapRaised(display,cover);
    XSetInputFocus(display,cover,RevertToParent,CurrentTime);
    Window windows[]={mock,cover,None};
    if(duplicate){
        windows[2]=XCreateSimpleWindow(display,root,10,10,830,600,0,0,0);
        XClassHint other={"wechat","wechat"};
        XSetClassHint(display,windows[2],&other);
        XStoreName(display,windows[2],"Weixin");
    }
    Atom active=XInternAtom(display,"_NET_ACTIVE_WINDOW",False);
    XChangeProperty(display,root,active,XA_WINDOW,32,PropModeReplace,(unsigned char*)&cover,1);
    XChangeProperty(display,root,XInternAtom(display,"_NET_CLIENT_LIST",False),XA_WINDOW,32,
                    PropModeReplace,(unsigned char*)windows,duplicate?3:2);
    XSelectInput(display,root,SubstructureNotifyMask);
    XSync(display,True);
    int in[2]; assert(pipe(in)==0);
    pid_t child=fork(); assert(child>=0);
    if(!child){
        dup2(in[0],0); close(in[0]); close(in[1]);
        if(!freopen("/dev/null","wb",stdout)) _exit(2);
        execl("/build/wxpipe","wxpipe",interactive ? "--interactive" : NULL,(char*)NULL);
        _exit(2);
    }
    close(in[0]);
    dprintf(in[1],"1 L 901 32 0\n2 L 350 180 0\n3 W 350 180 1\n4 T blocked\n5 H\n");
    settle(); settle();
    int clicks=0, requests=0;
    while(XPending(display)){
        XEvent e; XNextEvent(display,&e);
        assert(e.type!=KeyPress);
        if(e.type==ButtonPress){
            assert(e.xbutton.window==cover && e.xbutton.button==1 && e.xbutton.x==891);
            clicks++;
        }
        if(e.type==ClientMessage){
            assert(e.xclient.message_type==active && e.xclient.window==mock);
            requests++;
        }
    }
    dprintf(in[1],"6 Q\n"); close(in[1]);
    int status; assert(waitpid(child,&status,0)==child && status==0);
    printf("navigation interactive=%d browser=%d duplicate=%d close=%d activate=%d\n",
           interactive,browser,duplicate,clicks,requests);
    assert(clicks==(interactive && browser));
    assert(requests==(interactive && !duplicate));
    XDestroyWindow(display,cover);
    if(duplicate)XDestroyWindow(display,windows[2]);
}
static int foreground(Window root,Window target) {
    Atom type; int format; unsigned long n,after; unsigned char *data=NULL;
    int ok=XGetWindowProperty(display,root,XInternAtom(display,"_NET_ACTIVE_WINDOW",False),
                  0,1,False,XA_WINDOW,&type,&format,&n,&after,&data)==Success &&
           n==1 && format==32 && *(Window*)data==target;
    if(data) XFree(data);
    return ok;
}
static void wait_mapped(Window w) {
    XWindowAttributes a;
    for(int i=0;i<32;i++){
        if(XGetWindowAttributes(display,w,&a) && a.map_state==IsViewable) return;
        settle();
    }
    assert(!"Openbox did not map the test window");
}
static void with_openbox(Window root) {
    XClassHint client={"wechat","wechat"};
    XClassHint browser={"com.tencent.wechatappex","WeChatAppEx"};
    Window main_window=XCreateSimpleWindow(display,root,119,47,881,641,0,0,0);
    XSetClassHint(display,main_window,&client);
    XChangeProperty(display,main_window,XInternAtom(display,"_NET_WM_NAME",False),
                    XInternAtom(display,"UTF8_STRING",False),8,PropModeReplace,(unsigned char*)"Weixin",6);
    XMapWindow(display,main_window); wait_mapped(main_window);
    Window cover=XCreateSimpleWindow(display,root,99,49,922,638,0,0,0);
    XSetClassHint(display,cover,&browser);
    XStoreName(display,cover,"WeChat");
    XMapWindow(display,cover); wait_mapped(cover);
    // Explicitly set up the foreground instead of relying on focus-on-map.
    XRaiseWindow(display,cover);
    XSetInputFocus(display,cover,RevertToParent,CurrentTime);
    XFlush(display); settle();
    assert(foreground(root,cover));
    int in[2]; assert(pipe(in)==0);
    pid_t child=fork(); assert(child>=0);
    if(!child){
        dup2(in[0],0); close(in[0]); close(in[1]);
        if(!freopen("/dev/null","wb",stdout)) _exit(2);
        execl("/build/wxpipe","wxpipe","--interactive",(char*)NULL);
        _exit(2);
    }
    close(in[0]);
    for(int i=1;i<=2;i++){
        if(i==2){
            assert(XIconifyWindow(display,main_window,DefaultScreen(display)));
            XFlush(display); settle();
            assert(foreground(root,cover));
        }
        dprintf(in[1],"%d H\n",i);
        for(int j=0;j<8 && !foreground(root,main_window);j++) settle();
        assert(foreground(root,main_window));
        XWindowAttributes a;
        assert(XGetWindowAttributes(display,cover,&a) && a.map_state==IsViewable);
        printf("openbox restored %s main window, browser preserved\n",i==1?"covered":"minimized");
    }
    dprintf(in[1],"3 Q\n"); close(in[1]);
    int status; assert(waitpid(child,&status,0)==child && status==0);
}

int main(void){
    alarm(25);
    display=XOpenDisplay(":78");
    assert(display);
    Window root=DefaultRootWindow(display);
    if(getenv("TEST_OPENBOX")){
        with_openbox(root);
        XCloseDisplay(display);
        return 0;
    }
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
    XStoreName(display,mock,"Weixin");
    navigation(0,1,0);
    navigation(1,1,0);
    navigation(1,0,0);
    navigation(1,1,1);
    XCloseDisplay(display);
    return 0;
}
