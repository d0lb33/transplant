// GuestLauncher.dylib: a launcher, and the runtime it runs on (GuestHost.h). tools/build_ios.py links this file with a copy
// of runtime/ and the window layer when a build has --launcher. It is not part of the app itself.
#import "GuestHost.h"
#include "../runtime/refresh.h"
#include "../runtime/modes.h"

#include "MacWindow.h"

int daisy_refresh(void) { return 60; }
int daisy_lines_told(void) { return 0; }
#if TARGET_OS_MACCATALYST
void daisy_mac_asks(int full) { (void)full; }     // the window is the game's: a launcher moves nothing
#endif
#include <dlfcn.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdarg.h>

NSString *const DaisyIOSStatusNotification = @"DaisyIOSStatusNotification";
extern void pe2_init(int argc, char **argv);
extern void pe2_set_cwd_win(const char *path);
extern void pe2_set_cmdline(const char *exe_win, int argc, char **argv);
extern BOOL pe2_ios_wants_mouse_lock(void);

// ---------------------------------------------------------------- the app's functions, under their own names

static DaisyHost host;

#define X(type, name, params, args) type name params { return host.name args; }
DAISY_HOST_CALLS(X)
#undef X

@implementation NSBundle (DaisyLauncher)
+ (NSBundle *)daisyLauncherBundle { return (__bridge NSBundle *)host.bundle; }
@end

int daisy_zip_open(const char *path, int flags, ...) {
    va_list ap;
    va_start(ap, flags);
    int mode = flags & O_CREAT ? va_arg(ap, int) : 0;
    va_end(ap);
    return host.daisy_zip_open(path, flags, mode);
}

// ---------------------------------------------------------------- sound: every queue it started, to end with it

enum { QUEUES = 32 };
static AudioQueueRef queues[QUEUES];
static pthread_mutex_t queueLock = PTHREAD_MUTEX_INITIALIZER;

OSStatus daisy_queue_start(AudioQueueRef q) {
    pthread_mutex_lock(&queueLock);
    int at = -1;
    for (int i = 0; i < QUEUES; i++) {
        if (queues[i] == q) { at = i; break; }
        if (!queues[i] && at < 0) at = i;
    }
    if (at >= 0) queues[at] = q;
    pthread_mutex_unlock(&queueLock);
    if (at < 0) return kAudioQueueErr_CannotStart;      // one that could not be ended is not started
    return host.daisy_queue_start(q);
}
OSStatus daisy_queue_dispose(AudioQueueRef q, Boolean now) {
    pthread_mutex_lock(&queueLock);
    for (int i = 0; i < QUEUES; i++) if (queues[i] == q) queues[i] = NULL;
    pthread_mutex_unlock(&queueLock);
    return host.daisy_queue_dispose(q, now);
}
/* OpenAL plays by itself, whatever the program's threads do. Nothing but the launcher has used it yet. */
static void closeOpenAL(void) {
    void *lib = dlopen("/System/Library/Frameworks/OpenAL.framework/OpenAL", RTLD_NOW | RTLD_NOLOAD);
    if (!lib) return;
    void *(*current)(void) = dlsym(lib, "alcGetCurrentContext"), *(*deviceOf)(void *) = dlsym(lib, "alcGetContextsDevice");
    char (*use)(void *) = dlsym(lib, "alcMakeContextCurrent"), (*closeDevice)(void *) = dlsym(lib, "alcCloseDevice");
    void (*destroy)(void *) = dlsym(lib, "alcDestroyContext");
    void *context = current && deviceOf && use && closeDevice && destroy ? current() : NULL;
    if (context) {
        void *device = deviceOf(context);
        use(NULL);
        destroy(context);
        closeDevice(device);
    }
    dlclose(lib);
}
static void silence(void) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    // Disposing waits for the queue's own callback, which can be in the program. Elsewhere, so that this ends either way.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        for (int i = 0; i < QUEUES; i++) {
            pthread_mutex_lock(&queueLock);
            AudioQueueRef q = queues[i];
            queues[i] = NULL;
            pthread_mutex_unlock(&queueLock);
            if (q) host.daisy_queue_dispose(q, true);
        }
        closeOpenAL();
        dispatch_semaphore_signal(done);
    });
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)))
        fprintf(stderr, "launcher: its sound did not stop in 2 s\n");
}

// ---------------------------------------------------------------- the program

static pthread_mutex_t runLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t runEnded = PTHREAD_COND_INITIALIZER;
static BOOL ended;
static DaisyEnd how;
static char *rootPath;

static void finished(const DaisyEnd *e) {
    pthread_mutex_lock(&runLock);
    if (!ended) { ended = YES; how = *e; }
    pthread_cond_broadcast(&runEnded);
    pthread_mutex_unlock(&runLock);
}
static void endedElsewhere(uint32_t code, uint32_t caller) { finished(&(DaisyEnd){.code = code, .caller = caller}); }
static void leaveIt(void) { finished(&(DaisyEnd){.returned = 1}); }

static void *firstThread(void *unused) {
    (void)unused;
    pthread_setname_np("launcher main");
    @autoreleasepool {
        DaisyEnd e = {0};
        if (pe2_arm64_init_window(e.problem, sizeof e.problem)) { finished(&e); return NULL; }
        static BOOL ready;
        if (!ready) {
            pe2_init(1, (char *[]){(char *)pe2_program_exe, NULL});
            ready = YES;
        }
        char exe[512];
        snprintf(exe, sizeof exe, "%s\\%s", pe2_gamedir_win, pe2_module_rel(pe2_program_exe));
        // Windows starts a program from its own folder when the player opens it there
        char folder[512];
        snprintf(folder, sizeof folder, "%.*s", (int)(strrchr(exe, '\\') - exe), exe);
        pe2_set_cwd_win(folder);
        pe2_set_cmdline(exe, 0, NULL);
        daisy_run_program(pe2_program_exe, &e);
        finished(&e);
    }
    return NULL;
}

static void run(const char *root, const char *game, DaisyEnd *end) {
    setenv("PE2_ROOT", root, 1);
    pe2_can_start = strdup(game);
    pe2_pid_add = 0x10000;
    daisy_ended_elsewhere = endedElsewhere;
    ended = NO;
    pthread_t th;
    pthread_attr_t at;
    pthread_attr_init(&at);
    pthread_attr_setstacksize(&at, 8u << 20);
    pthread_attr_set_qos_class_np(&at, QOS_CLASS_USER_INTERACTIVE, 0);
    int bad = pthread_create(&th, &at, firstThread, NULL);
    pthread_attr_destroy(&at);
    if (bad) { *end = (DaisyEnd){0}; snprintf(end->problem, sizeof end->problem, "no thread for it"); return; }
    pthread_detach(th);
    pthread_mutex_lock(&runLock);
    while (!ended) pthread_cond_wait(&runEnded, &runLock);
    *end = how;
    pthread_mutex_unlock(&runLock);
    fflush(NULL);
}

static int borrowed(void) { return pe2_window_borrowed; }
static int end(void) {
    silence();
    int left = pe2_end_program(2);
    if (pe2_window_borrowed) left = pe2_quiet_program(5);
    // only now its windows: a thread that still ran would have found them gone in the middle of a message
    dispatch_sync(dispatch_get_main_queue(), ^{ pe2_ios_remove_windows(); });
    if (left) fprintf(stderr, "launcher: %d of its threads still run; its memory stays\n", left);
    else if (pe2_window_borrowed) usleep(250000);       // the graphics chip's last pictures: their handlers note them in this memory
    else pe2_drop_window();
    return left;
}

__attribute__((visibility("default"))) const DaisyLauncherGuest *daisy_launcher_guest(const DaisyHost *h, uint32_t size) {
    if (size != sizeof host) return NULL;               // built from other sources than the app
    host = *h;
    static DaisyLauncherGuest guest;
    guest = (DaisyLauncherGuest){pe2_program_exe, pe2_ios_attach_windows, pe2_ios_handle_presses,
                                 pe2_ios_wants_mouse_lock, pe2_lend_window, borrowed, run, pe2_handoff_age, leaveIt, pe2_handoff_ready, end};
    return &guest;
}
