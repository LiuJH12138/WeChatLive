#define _POSIX_C_SOURCE 200809L
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/Xatom.h>
#include <X11/keysym.h>
#include <X11/XKBlib.h>
#include <X11/extensions/XTest.h>
#include <X11/extensions/XShm.h>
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
#include <sys/wait.h>
#include <signal.h>
#include <jpeglib.h>

enum { W=1120, H=736, HZ=30 };
static Display *d;
static Window root;
static Atom atom_active, atom_wm_name, atom_client_list;
static int interactive;
static uint32_t event_id;
static unsigned move_step;
static Window demo;
static int home_x, home_y;
static volatile sig_atomic_t stopping;

static void on_signal(int sig) { (void)sig; stopping=1; }
static uint64_t micros(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC,&t);
    return (uint64_t)t.tv_sec*1000000 + t.tv_nsec/1000;
}
static int all(unsigned char *p,size_t remaining) {
    while (remaining) {
        ssize_t n=write(STDOUT_FILENO,p,remaining);
        if (n < 0 && errno==EINTR) continue;
        if (n<=0) return 0;
        remaining-=n;
        p+=n;
    }
    return 1;
}
static Window active(void) {
    Atom type; int format; unsigned long n,after; unsigned char *v=NULL;
    Window w=None;
    if(XGetWindowProperty(d,root,atom_active,
       0,1,False,XA_WINDOW,&type,&format,&n,&after,&v)==Success && n==1 && format==32)
        w=*(Window *)v;
    if (v) XFree(v);
    return w;
}
static int client_window(Window w) {
    if (w==None) return 0;
    XClassHint hint={0};
    if (!XGetClassHint(d,w,&hint)) return 0;
    int ok=hint.res_class && (!strcasecmp(hint.res_class,"wechat") || !strcasecmp(hint.res_class,"weixin"));
    if (hint.res_class) XFree(hint.res_class);
    if (hint.res_name) XFree(hint.res_name);
    return ok;
}
static Window top_ancestor(Window w) {
    Window r=None,parent=None,*children=NULL;
    unsigned n=0;
    while (w && XQueryTree(d,w,&r,&parent,&children,&n)) {
        if (children) XFree(children);
        children=NULL;
        if (parent==root) return w;
        if (parent==None) return None;
        w=parent;
    }
    return None;
}
static int topmost_at(Window w,int x,int y) {
    Window target=top_ancestor(w);
    if (!target) return 0;
    Window r=None,parent=None,*children=NULL;
    unsigned n=0;
    if (!XQueryTree(d,root,&r,&parent,&children,&n)) return 0;
    int ok=0;
    for (unsigned i=n;i>0;i--) {
        Window c=children[i-1];
        XWindowAttributes a;
        if (!XGetWindowAttributes(d,c,&a) || a.map_state!=IsViewable || a.class==InputOnly) continue;
        if (x>=a.x && y>=a.y && x<a.x+a.width && y<a.y+a.height) {
            ok=(c==target);
            break;
        }
    }
    if (children) XFree(children);
    return ok;
}
// The embedded browser is not a chat client. Only its title-bar close
// control is clickable, never page content, scrolling or clipboard input.
static int browser_close(Window w,int x,int y) {
    if(!w) return 0;
    XClassHint hint={0};
    if(!XGetClassHint(d,w,&hint)) return 0;
    int browser=hint.res_class && hint.res_name &&
        !strcmp(hint.res_class,"WeChatAppEx") && !strcmp(hint.res_name,"com.tencent.wechatappex");
    if(hint.res_class) XFree(hint.res_class);
    if(hint.res_name) XFree(hint.res_name);
    XWindowAttributes a; Window child; int u,v;
    return browser && XGetWindowAttributes(d,w,&a) && a.map_state==IsViewable &&
        a.width>=440 && a.height>=560 && XTranslateCoordinates(d,root,w,x,y,&u,&v,&child) &&
        u>=a.width-43 && u<a.width-10 && v>=11 && v<32 && topmost_at(w,x,y);
}

static int is_main(Window w) {
    Window parent; XWindowAttributes a; XTextProperty title={0};
    if(!client_window(w) || XGetTransientForHint(d,w,&parent) ||
       !XGetWindowAttributes(d,w,&a) || a.width<420 || a.height<408) return 0;
    if(!XGetTextProperty(d,w,&title,atom_wm_name) &&
       !XGetWMName(d,w,&title)) return 0;
    const char *name=(const char*)title.value;
    int match=title.format==8 && name && strlen(name)==title.nitems &&
        (!strcmp(name,"Weixin") || !strcmp(name,"WeChat") || !strcmp(name,"微信"));
    if(title.value) XFree(title.value);
    return match;
}

// Ask the window manager to restore/raise one unambiguous main window.
// Never close a dialog, generate keystrokes, or guess a chat coordinate.
static Window request_main(void) {
    Atom type; int format; unsigned long n,after; unsigned char *data=NULL;
    Window target=None;
    if(XGetWindowProperty(d,root,atom_client_list,
        0,256,False,XA_WINDOW,&type,&format,&n,&after,&data)==Success &&
        type==XA_WINDOW && format==32 && !after) {
        Window *list=(Window*)data;
        for(unsigned long i=0;i<n;i++) {
            if(!is_main(list[i])) continue;
            if(target) {target=None; break;}
            target=list[i];
        }
    }
    if(data) XFree(data);
    if(!target) return None;
    XEvent e={0};
    e.xclient.type=ClientMessage;
    e.xclient.display=d;
    e.xclient.window=target;
    e.xclient.message_type=atom_active;
    e.xclient.format=32;
    e.xclient.data.l[0]=2; // pager request explicitly initiated by the user
    e.xclient.data.l[1]=CurrentTime;
    if(!XSendEvent(d,root,False,SubstructureRedirectMask|SubstructureNotifyMask,&e)) return None;
    XFlush(d);
    return target;
}

static Window requested;
static uint64_t deadline;
static uint32_t request_id, home_flags, edit_status;
static void check_main(void) {
    if(!request_id) return;
    if(requested && active()==requested) home_flags=8;
    else if(!requested || micros()>=deadline) home_flags=16;
    else return;
    edit_status=0;
    event_id=request_id;
    request_id=0;
}

// A transient window can disappear while the window list is inspected.
static int (*previous_error)(Display *,XErrorEvent *);
static int x_error(Display *display,XErrorEvent *e) {
    if(e->error_code==BadWindow) return 0;
    return previous_error(display,e);
}


// Optional local benchmark: move the small, active login window, without
// buttons or keyboard events. It measures movement, not new chat content.
static void begin_demo(void) {
    Window w=active();
    XWindowAttributes a;
    if (demo || !client_window(w) || !XGetWindowAttributes(d,w,&a)
        || a.map_state!=IsViewable || a.width!=280 || a.height!=380) return;
    int left,top; Window child;
    if(!XTranslateCoordinates(d,w,root,0,0,&left,&top,&child)
       || abs(left-(W-a.width)/2)>3 || abs(top-(H-a.height)/2)>3) return;
    Window r=None,parent=None,*children=NULL;
    unsigned n=0;
    while (XQueryTree(d,w,&r,&parent,&children,&n)) {
        if (children) XFree(children);
        children=NULL;
        if (parent==root) break;
        if (parent==None) return;
        w=parent;
    }
    if (parent!=root || !XGetWindowAttributes(d,w,&a) || a.x<70 || a.x+a.width>W-70) return;
    home_x=a.x;home_y=a.y;
    demo=w;move_step=0;
}
static void stop_demo(void) {
    if (!demo) return;
    XMoveWindow(d,demo,home_x,home_y);
    XSync(d,False);
    demo=None;
}
static void advance_demo(void) {
    if (!demo) return;
    if (++move_step>=180) { stop_demo();return; }
    int k=move_step%60;
    int dx=(k<=15 ? k : k<=45 ? 30-k : k-60)*4;
    XMoveWindow(d,demo,home_x+dx,home_y);
    XFlush(d);
}
static int inside(Window w,int x,int y,int clicking) {
    XWindowAttributes a; Window child; int u,v;
    if(!client_window(w) || !XGetWindowAttributes(d,w,&a) || a.map_state!=IsViewable ||
       !XTranslateCoordinates(d,root,w,x,y,&u,&v,&child)) return 0;
    if(u<5 || v<5 || u>=a.width-5 || v>=a.height-5) return 0;
    if(clicking && !topmost_at(w,x,y)) return 0;
    // A resized Weixin main window can be as small as 420 x 408.
    // Keep the bottom-right exclusion at all chat sizes, without
    // blocking the separate, smaller login prompt.
    if (clicking && (a.width>605 || (a.width>=420 && a.height>=408))
        && v>=a.height-65 && u>=a.width-210) return 0;
    return 1;
}
static void pointer(int x,int y,int btn,int count) {
    XTestFakeMotionEvent(d,DefaultScreen(d),x,y,CurrentTime);
    for(int i=0;i<count;i++){
        XTestFakeButtonEvent(d,btn,True,CurrentTime);
        XTestFakeButtonEvent(d,btn,False,CurrentTime);
    }
    XFlush(d);
}
// Isolated X clipboard only. No shell evaluation, no key code relay.
static int insert_text(const char *s) {
    size_t n=strlen(s);
    if (!n || n>480) return 0;
    for(size_t i=0;i<n;i++) if((unsigned char)s[i]<32 || (unsigned char)s[i]==127) return 0;
    Window w=active();
    XWindowAttributes a;
    if(!client_window(w) || !XGetWindowAttributes(d,w,&a) || a.width<700) return 0;
    int pipefd[2];
    if(pipe(pipefd)) return 0;
    pid_t pid=fork();
    if(pid==0){
        if(dup2(pipefd[0],0)<0)_exit(1);
        close(pipefd[0]);close(pipefd[1]);
        int devnull=open("/dev/null",O_RDWR);
        if(devnull<0 || dup2(devnull,1)<0 || dup2(devnull,2)<0)_exit(1);
        if(devnull>2)close(devnull);
        execlp("xclip","xclip","-selection","clipboard","-in","-loops","1","-target","UTF8_STRING",(char*)NULL);
        _exit(1);
    }
    close(pipefd[0]);
    size_t written=0;
    if(pid>0){
        while(written<n){
            ssize_t wlen=write(pipefd[1],s+written,n-written);
            if(wlen<0 && errno==EINTR) continue;
            if(wlen<=0) break;
            written+=(size_t)wlen;
        }
    }
    close(pipefd[1]);
    int status=0;
    pid_t waited=0;
    if(pid>0){
        uint64_t wait_until=micros()+1500000;
        while(1){
            waited=waitpid(pid,&status,WNOHANG);
            if(waited==pid) break;
            if(waited<0 && errno==EINTR) continue;
            if(waited<0) break;
            if(micros()>=wait_until){
                kill(pid,SIGKILL);
                do { waited=waitpid(pid,&status,0); } while(waited<0 && errno==EINTR);
                return 0;
            }
            struct timespec nap={0,10000000};
            nanosleep(&nap,NULL);
        }
    }
    if(pid<0 || waited!=pid || !WIFEXITED(status) || WEXITSTATUS(status) || written!=n || active()!=w) return 0;
    KeyCode mod=XKeysymToKeycode(d,XK_Control_L),v=XKeysymToKeycode(d,XK_v);
    if(!mod || !v) return 0;
    XTestFakeKeyEvent(d,mod,True,0);XTestFakeKeyEvent(d,v,True,0);
    XTestFakeKeyEvent(d,v,False,0);XTestFakeKeyEvent(d,mod,False,0);
    XFlush(d);
    return 1;
}
// Direct editing is exclusive to interactive streams. Do not turn text into
// protocol lines or translate line breaks to keystrokes.
static int personal;
static Window editor;
static int target_ok(Window w) {
    XWindowAttributes a;
    return w && client_window(w) && XGetWindowAttributes(d,w,&a) && a.map_state==IsViewable;
}
static void stroke(KeySym sym,KeySym modifier) {
    KeyCode key=XKeysymToKeycode(d,sym),mod=modifier?XKeysymToKeycode(d,modifier):0;
    if(!key || (modifier && !mod))return;
    if(mod)XTestFakeKeyEvent(d,mod,True,0);
    XTestFakeKeyEvent(d,key,True,0);
    XTestFakeKeyEvent(d,key,False,0);
    if(mod)XTestFakeKeyEvent(d,mod,False,0);
    XFlush(d);
}
static int edit_key(const char *name){
    static const struct {const char *name;KeySym key;KeySym mod;} keys[]={
        {"back",XK_BackSpace,0},{"delete",XK_Delete,0},{"escape",XK_Escape,0},
        {"left",XK_Left,0},{"right",XK_Right,0},{"up",XK_Up,0},{"down",XK_Down,0},
        {"home",XK_Home,0},{"end",XK_End,0},{"select",XK_a,XK_Control_L},
        {"undo",XK_z,XK_Control_L},{"shiftLeft",XK_Left,XK_Shift_L},
        {"shiftRight",XK_Right,XK_Shift_L},{"shiftUp",XK_Up,XK_Shift_L},
        {"shiftDown",XK_Down,XK_Shift_L}
    };
    for(unsigned i=0;i<sizeof keys/sizeof *keys;i++){
        if(!strcmp(keys[i].name,name)){stroke(keys[i].key,keys[i].mod);return 1;}
    }
    return 0;
}
static int digit(char c) {
    if(c>='0'&&c<='9')return c-'0';
    if(c>='a'&&c<='f')return c-'a'+10;
    return -1;
}
static int payload(char *s,int files) {
    size_t n=strlen(s);
    if(!n || n%2 || n>65536)return 0;
    for(size_t i=0;i<n;i+=2){
        int a=digit(s[i]),b=digit(s[i+1]);
        if(a<0||b<0)return 0;
        int c=a*16+b;
        if(!c || c==127 || (c<32 && c!=10 && c!=9 && !(files && c==13)))return 0;
        s[i/2]=(char)c;
    }
    s[n/2]=0;
    if(files){
        const char *prefix="file:///home/wechat/Downloads/WeChatLive/";
        char *p=s;
        int count=0;
        while(*p){
            if(++count>9 || strncmp(p,prefix,strlen(prefix)))return 0;
            p+=strlen(prefix);
            for(int i=0;i<32;i++)if(digit(*p++)<0)return 0;
            if(*p++!='/')return 0;
            char *end=strstr(p,"\r\n");
            if(!end || end==p || *p=='.') return 0;
            for(;p<end;p++)if(*p<33 || *p=='/' || *p=='\\')return 0;
            p+=2;
        }
    }
    return 1;
}

// Serve the actual MIME data in the independent X server. Clients may first
// query TARGETS, or request the content more than once during a single paste.
static Window owner;
static Atom clipboard, targets, mime, gnome, plain;
static char clip[32769], copied[32775];
static int is_file;
static uint64_t expires;
static void clear_clip(void) {
    if(owner && XGetSelectionOwner(d,clipboard)==owner)
        XSetSelectionOwner(d,clipboard,None,CurrentTime);
    expires=0;
    memset(clip,0,sizeof clip);
    memset(copied,0,sizeof copied);
    XFlush(d);
}
static int selection_events(void) {
    int served=0;
    while(XPending(d)){
        XEvent ev;XNextEvent(d,&ev);
        if(ev.type!=SelectionRequest)continue;
        XSelectionRequestEvent *req=&ev.xselectionrequest;
        XEvent reply={0};
        reply.xselection=(XSelectionEvent){.type=SelectionNotify,.display=d,
            .requestor=req->requestor,.selection=req->selection,.target=req->target,
            .property=None,.time=req->time};
        Atom dest=req->property?req->property:req->target;
        if(expires && req->selection==clipboard && req->owner==owner){
            if(req->target==targets){
                Atom types[]={targets,mime,is_file?gnome:plain};
                XChangeProperty(d,req->requestor,dest,XA_ATOM,32,PropModeReplace,
                                (unsigned char*)types,3);
                reply.xselection.property=dest;
            }else if(req->target==mime || req->target==(is_file?gnome:plain)){
                const char *data=req->target==gnome?copied:clip;
                XChangeProperty(d,req->requestor,dest,req->target,8,PropModeReplace,
                                (unsigned char*)data,(int)strlen(data));
                reply.xselection.property=dest;served=1;
            }
        }
        XSendEvent(d,req->requestor,False,0,&reply);XFlush(d);
    }
    if(expires && micros()>=expires)clear_clip();
    return served;
}
static int paste(Window w,char *data,int files){
    if(!payload(data,files))return 0;
    // Use ordinary key events for single ASCII characters on Xvfb's US map.
    if(!files && !data[1] && (unsigned char)*data>=32 && (unsigned char)*data<=126){
        KeySym sym=(unsigned char)*data;
        KeyCode code=XKeysymToKeycode(d,sym);
        if(code && (XkbKeycodeToKeysym(d,code,0,0)==sym || XkbKeycodeToKeysym(d,code,0,1)==sym)){
            stroke(sym,XkbKeycodeToKeysym(d,code,0,0)==sym?0:XK_Shift_L);
            return 1;
        }
    }
    if(!owner){
        owner=XCreateSimpleWindow(d,root,0,0,1,1,0,0,0);
        clipboard=XInternAtom(d,"CLIPBOARD",False);
        targets=XInternAtom(d,"TARGETS",False);
        gnome=XInternAtom(d,"x-special/gnome-copied-files",False);
        plain=XInternAtom(d,"text/plain;charset=utf-8",False);
    }
    mime=XInternAtom(d,files?"text/uri-list":"UTF8_STRING",False);
    is_file=files;
    strcpy(clip,data);
    if(files){
        char *to=copied;
        memcpy(to,"copy\n",5);to+=5;
        for(char *p=data;*p;p++)if(*p!='\r')*to++=*p;
        to[-1]=0;
    }
    expires=micros()+10000000;
    XSetSelectionOwner(d,clipboard,owner,CurrentTime);
    if(XGetSelectionOwner(d,clipboard)!=owner || active()!=w){clear_clip();return 0;}
    stroke(XK_v,XK_Control_L);
    // Serialize consecutive commits so a fast typist cannot replace one
    // composition with the next before the editor has fetched the first.
    uint64_t until=micros()+900000;
    while(!stopping && micros()<until){
        if(selection_events())return 1;
        struct pollfd fd={.fd=ConnectionNumber(d),.events=POLLIN};
        poll(&fd,1,15);
    }
    return 0;
}


static void command(char *s) {
    unsigned eid; int end=0,x,y,z;
    if (sscanf(s,"%u %n",&eid,&end)!=1 || !end || !s[end]) return;
    s+=end;
    if(!strcmp(s,"Q")) {stopping=1;return;}
    if(request_id) return;
    if(interactive && !demo && eid && !strcmp(s,"H")) {
        editor=None;
        requested=request_main();
        request_id=eid; home_flags=0;
        deadline=micros()+1000000;
        return;
    }
    if(!strcmp(s,"B")) {begin_demo();home_flags=0;edit_status=0;event_id=eid;return;}
    if(!strcmp(s,"P")) {home_flags=0;edit_status=0;event_id=eid;return;}
    if(!interactive || demo || strlen(s)<3 || s[1]!=' ') return;
    if(s[0]=='U' || s[0]=='F' || s[0]=='K' || s[0]=='R') {
        Window w=active();
        int ok=0;
        if(target_ok(w)){
            if(s[0]=='K' && (!strcmp(s+2,"escape") || editor==w))ok=edit_key(s+2);
            else if(s[0]=='R' && editor==w && (!strcmp(s+2,"once") || (personal && !strcmp(s+2,"enter")))){
                stroke(XK_Return,0);ok=1;
            }else if(editor==w && (s[0]=='U' || s[0]=='F'))ok=paste(w,s+2,s[0]=='F');
        }
        home_flags=0;
        event_id=eid;
        edit_status=ok?32u:64u;
        return;
    }
    if(s[0]=='T') {home_flags=0;edit_status=insert_text(s+2)?32u:64u;event_id=eid;return;}
    if(sscanf(s+2,"%d %d %d",&x,&y,&z)!=3 || x<0 || y<0 || x>=W || y>=H) return;
    if(s[0]=='M') pointer(x,y,0,0);
    else if(s[0]=='L' || s[0]=='J') {
        Window w=active();
        editor=None;
        int allowed=personal || s[0]=='J';
        if(!(inside(w,x,y,!allowed) || browser_close(w,x,y)) || active()!=w) return;
        pointer(x,y,1,1);
        if(client_window(w))editor=w;
    }
    else if(s[0]=='W' && z && z>=-5 && z<=5 && inside(active(),x,y,0))
        pointer(x,y,z>0?4:5,abs(z));
    else return;
    home_flags=0;edit_status=0;
    event_id=eid;
}
static int commands(int delay){
    static char line[65600]; static size_t used;
    selection_events();
    struct pollfd fd={.fd=0,.events=POLLIN};
    int count=poll(&fd,1,delay);
    if (count<=0) return count==0 || errno==EINTR;
    char b[512];
    ssize_t n=read(0,b,sizeof b);
    if (n<=0) return 0;
    for(ssize_t i=0;i<n;i++){
        if(b[i]=='\n'){
            line[used]=0;
            command(line);
            used=0;
        } else if(b[i] && used<sizeof line-1) line[used++]=b[i];
        else return 0;
    }
    return 1;
}
static int sendjpeg(XImage *im,unsigned seq,uint32_t state){
    struct jpeg_compress_struct enc;
    struct jpeg_error_mgr err;
    enc.err=jpeg_std_error(&err);
    jpeg_create_compress(&enc);
    unsigned char *buf=NULL; unsigned long size=0;
    jpeg_mem_dest(&enc,&buf,&size);
    enc.image_width=W;enc.image_height=H;
    enc.input_components=4;enc.in_color_space=JCS_EXT_BGRX;
    jpeg_set_defaults(&enc);
    enc.comp_info[0].h_samp_factor=1;
    enc.comp_info[0].v_samp_factor=1;
    jpeg_set_quality(&enc,89,TRUE);
    jpeg_start_compress(&enc,TRUE);
    JSAMPROW rows[H];
    for(int y=0;y<H;y++) rows[y]=(unsigned char*)im->data+(size_t)im->bytes_per_line*y;
    while(enc.next_scanline<H) {
        jpeg_write_scanlines(&enc,&rows[enc.next_scanline],H-enc.next_scanline);
    }
    jpeg_finish_compress(&enc);
    jpeg_destroy_compress(&enc);
    if(!size || size>4000000) { free(buf); return 0; }
    uint32_t header[]={0x34584c57,(uint32_t)size,seq,event_id,state};
    int ok=all((unsigned char*)header,sizeof header) && all(buf,size);
    free(buf);return ok;
}
int main(int argc,char **argv){
    personal=argc==2 && !strcmp(argv[1],"--personal");
    interactive=personal || (argc==2 && !strcmp(argv[1],"--interactive"));
    signal(SIGPIPE,SIG_IGN);
    signal(SIGTERM,on_signal);signal(SIGINT,on_signal);
    if(!(d=XOpenDisplay(":78"))) return 2;
    previous_error=XSetErrorHandler(x_error);
    root=DefaultRootWindow(d);
    atom_active=XInternAtom(d,"_NET_ACTIVE_WINDOW",False);
    atom_wm_name=XInternAtom(d,"_NET_WM_NAME",False);
    atom_client_list=XInternAtom(d,"_NET_CLIENT_LIST",False);
    int screen=DefaultScreen(d);
    if(DisplayWidth(d,screen)!=W || DisplayHeight(d,screen)!=H || !XShmQueryExtension(d)) return 3;
    XShmSegmentInfo si={0};
    XImage *im=XShmCreateImage(d,DefaultVisual(d,screen),DefaultDepth(d,screen),ZPixmap,NULL,&si,W,H);
    if(!im || im->bits_per_pixel!=32 || im->byte_order!=LSBFirst || im->red_mask!=0xff0000) return 4;
    size_t bytes=(size_t)im->bytes_per_line*H;
    unsigned char *prev=malloc(bytes);
    if(!prev) return 5;
    si.shmid=shmget(IPC_PRIVATE,bytes,IPC_CREAT|0600);
    if(si.shmid<0) return 6;
    si.shmaddr=im->data=shmat(si.shmid,NULL,0);
    si.readOnly=False;
    int attached=si.shmaddr!=(void*)-1 && XShmAttach(d,&si);
    XSync(d,False);
    shmctl(si.shmid,IPC_RMID,NULL);
    if(!attached) return 7;
    unsigned seq=0,last_event=0;
    uint64_t next=micros(),last=0;
    while(!stopping){
        uint64_t t=micros();
        if(t<next) {if(!commands((int)((next-t+999)/1000)))break;continue;}
        if(!commands(0) || stopping) break;
        next+=1000000/HZ;
        if(next<t)next=t+1000000/HZ;
        advance_demo();
        check_main();
        if(!XShmGetImage(d,root,im,0,0,AllPlanes)) break;
        int changed=!seq || memcmp(prev,im->data,bytes);
        if(!changed && last_event==event_id && t-last<1000000) continue;
        if(changed) memcpy(prev,im->data,bytes);
        if(!sendjpeg(im,++seq,(changed?1u:0u)|(demo?2u:0u)|4u|home_flags|edit_status)) break;
        last=t;last_event=event_id;
    }
    stop_demo();
    clear_clip();
    XShmDetach(d,&si);XSync(d,False);XDestroyImage(im);
    shmdt(si.shmaddr);free(prev);XCloseDisplay(d);return 0;
}
