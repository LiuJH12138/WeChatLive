#define _POSIX_C_SOURCE 200809L
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/Xatom.h>
#include <X11/keysym.h>
#include <X11/extensions/XTest.h>
#include <X11/extensions/XShm.h>
#include <errno.h>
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
    if(XGetWindowProperty(d,root,XInternAtom(d,"_NET_ACTIVE_WINDOW",False),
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
// Optional local benchmark: move the small, active login window, without
// buttons or keyboard events. It measures movement, not new chat content.
static void begin_demo(void) {
    Window w=active();
    XWindowAttributes a;
    if (demo || !client_window(w) || !XGetWindowAttributes(d,w,&a)
        || a.width>605 || a.width<200 || a.height>660) return;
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
    if (clicking && a.width>605 && v>a.height-65 && u>a.width-210) return 0;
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
static void insert_text(const char *s) {
    size_t n=strlen(s);
    if (!n || n>480) return;
    for(size_t i=0;i<n;i++) if((unsigned char)s[i]<32 || (unsigned char)s[i]==127) return;
    Window w=active();
    XWindowAttributes a;
    if(!client_window(w) || !XGetWindowAttributes(d,w,&a) || a.width<700) return;
    int pipefd[2];
    if(pipe(pipefd)) return;
    pid_t pid=fork();
    if(pid==0){
        dup2(pipefd[0],0);close(pipefd[0]);close(pipefd[1]);close(1);
        execlp("xclip","xclip","-selection","clipboard","-in","-loops","1","-target","UTF8_STRING",(char*)NULL);
        _exit(1);
    }
    close(pipefd[0]);
    ssize_t written=pid>0 ? write(pipefd[1],s,n) : -1;
    close(pipefd[1]);
    int status=0;
    if(pid<0 || waitpid(pid,&status,0)!=pid || status || written!=(ssize_t)n || active()!=w) return;
    KeyCode mod=XKeysymToKeycode(d,XK_Control_L),v=XKeysymToKeycode(d,XK_v);
    if(!mod || !v) return;
    XTestFakeKeyEvent(d,mod,True,0);XTestFakeKeyEvent(d,v,True,0);
    XTestFakeKeyEvent(d,v,False,0);XTestFakeKeyEvent(d,mod,False,0);
    XFlush(d);
}
static void command(char *s) {
    unsigned eid; int end=0,x,y,z;
    if (sscanf(s,"%u %n",&eid,&end)!=1 || !end || !s[end]) return;
    s+=end;
    if(!strcmp(s,"Q")) {stopping=1;return;}
    if(!strcmp(s,"B")) {begin_demo();event_id=eid;return;}
    if(!strcmp(s,"P")) {event_id=eid;return;}
    if(!interactive || demo || strlen(s)<3 || s[1]!=' ') return;
    if(s[0]=='T') {insert_text(s+2);event_id=eid;return;}
    if(sscanf(s+2,"%d %d %d",&x,&y,&z)!=3 || x<0 || y<0 || x>=W || y>=H) return;
    if(s[0]=='M') pointer(x,y,0,0);
    else if(s[0]=='L' && inside(active(),x,y,1)) pointer(x,y,1,1);
    else if(s[0]=='W' && z && z>=-5 && z<=5 && inside(active(),x,y,0))
        pointer(x,y,z>0?4:5,abs(z));
    else return;
    event_id=eid;
}
static int commands(int delay){
    static char line[640]; static size_t used;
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
    while(enc.next_scanline<H) {
        JSAMPROW row=(unsigned char*)im->data+im->bytes_per_line*enc.next_scanline;
        jpeg_write_scanlines(&enc,&row,1);
    }
    jpeg_finish_compress(&enc);
    jpeg_destroy_compress(&enc);
    uint32_t header[]={0x34584c57,(uint32_t)size,seq,event_id,state};
    int ok=all((unsigned char*)header,sizeof header) && all(buf,size);
    free(buf);return ok;
}
int main(int argc,char **argv){
    interactive=argc==2 && !strcmp(argv[1],"--interactive");
    signal(SIGPIPE,SIG_IGN);
    signal(SIGTERM,on_signal);signal(SIGINT,on_signal);
    if(!(d=XOpenDisplay(":78"))) return 2;
    root=DefaultRootWindow(d);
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
        if(!XShmGetImage(d,root,im,0,0,AllPlanes)) break;
        int changed=!seq || memcmp(prev,im->data,bytes);
        if(!changed && last_event==event_id && t-last<1000000) continue;
        if(changed) memcpy(prev,im->data,bytes);
        if(!sendjpeg(im,++seq,(changed?1u:0u)|(demo?2u:0u))) break;
        last=t;last_event=event_id;
    }
    stop_demo();
    XShmDetach(d,&si);XSync(d,False);XDestroyImage(im);
    shmdt(si.shmaddr);free(prev);XCloseDisplay(d);return 0;
}
