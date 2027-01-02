// Tells why frames are late, for any program: frame times on the processor's and the screen's side, what each thread
// spent, where the busiest ones were, and the state of the device. One thread does the measuring and all the printing,
// so a frame pays only for a few stores. docs/IOS.md explains the lines; tools/perf_report.py reads them.
#import <UIKit/UIKit.h>
#import <os/lock.h>
#import "PerfMonitor.h"
#include "../w64/vm_free.h"
#include "../runtime/slow.h"
#ifdef DAISY_IOS_DIAGNOSTICS
#import "Diagnostics.h"
#endif
#include <dlfcn.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach-o/getsect.h>
#include <os/proc.h>
#include <pthread.h>
#include <stdatomic.h>
#include <sys/resource.h>
extern int proc_pid_rusage(int pid, int flavor, rusage_info_t *out);
// The rests given to loops that wait for another thread (arm64/spin.h) and for the clock (k32_core.c), where they exist
__attribute__((weak)) void w64_files_text(char *s, size_t cap) { if (cap) *s = 0; }     // of 64-bit games only
__attribute__((weak)) int pe2_resting(int which) { (void)which; return -1; }
__attribute__((weak)) void pe2_spin_times(double t[3]) { t[0] = t[1] = t[2] = 0; }
// Functions of Windows that took long, and waits for a lock (runtime/slow.h). A Mac game has neither
__attribute__((weak)) int pe2_slow_events(slow_event *out, int most) { (void)out; (void)most; return 0; }
__attribute__((weak)) int pe2_slow_waits(slow_wait *out, int most) { (void)out; (void)most; return 0; }
#ifdef DAISY_LIBRARY_HOST       // the app has the runtimes of 32-bit and 64-bit games
#import "Engine64.h"
#import "MacControls.h"
#define pe2_resting(which) (daisy_mac ? -1 : daisy_wide ? daisy_engine64.resting(which) : pe2_resting(which))
#define pe2_spin_times(t) (daisy_wide ? daisy_engine64.spin_times(t) : pe2_spin_times(t))
#define pe2_slow_events(e, n) (daisy_mac ? 0 : daisy_wide ? daisy_engine64.slow_events(e, n) : pe2_slow_events(e, n))
#define pe2_slow_waits(w, n) (daisy_mac ? 0 : daisy_wide ? daisy_engine64.slow_waits(w, n) : pe2_slow_waits(w, n))
#define w64_files_text(s, n) (daisy_wide ? daisy_engine64.files_text(s, n) : w64_files_text(s, n))
#endif

enum { FRAMES = 8192, SHOWN = 8192, HITCHES = 16, WATCHED = 4, RECENT = 256, WINDOW = 640, THREADS = 512 };
typedef struct { double at, took, usual, gpu; daisy_frame_parts parts; } hitch;

// Written by the presenting thread and Metal's callbacks, read by the monitor
static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
static struct { double at, took; } frames[FRAMES];
static uint64_t frameCount;
static double lastFrame, usual;                     // usual: the median frame of the last second, 0 before there is one
static double shown[SHOWN], lastShown;
static uint32_t shownCount, neverShown;
#if !TARGET_OS_SIMULATOR
static struct { uint64_t number; double given, ready; } pictures[16];       // when the program handed each over, and when the graphics chip was done with it
#endif
static double lateGiven, lateDone;                  // of the others: how long before their turn they were handed over, and how long after it they were done
static uint32_t lateCount, lateReady;               // pictures that came more than a quarter of their time late, and how many of those had been ready
static double gpuBusy, gpuUntil, gpuAtFrame;        // seconds the GPU ran, overlapping work counted once
static hitch hitches[HITCHES];
static uint32_t hitchCount;
static daisy_frame_parts detail;
static uint32_t width, height;
static NSHashTable<CAMetalLayer *> *layers;
NSString *const DaisyMetalHUDKey = @"DaisyMetalHUD";
static BOOL metalHUD, hudReady, hudThere;       // hudReady: Metal was told of it. hudThere: Apple's library for it is loaded, or Metal loads it at its first use
static daisy_perf_stats stats;
static _Atomic uint64_t framesShown;
static _Atomic int away;
static _Atomic int behind, wasBehind;       // a Mac shows another app in front, now or at some time in this window
static _Atomic uint64_t presenting;                 // the thread that shows the frames
static uintptr_t imageStart, imageSize;

uint64_t daisy_frames(void) { return atomic_load_explicit(&framesShown, memory_order_relaxed); }

// ---------------------------------------------------------------- the renderer's side

static void applyHUD(CAMetalLayer *layer, BOOL on) {
    dispatch_async(dispatch_get_main_queue(), ^{ layer.developerHUDProperties = on ? @{@"mode": @"default"} : hudReady ? @{@"mode": @"disabled"} : nil; });
}
static void tellMetal(void) {
    setenv("MTL_HUD_ENABLED", "1", 1);
#if TARGET_OS_MACCATALYST
    setenv("MTL_HUD_SCALE", "0.12", 0);     // a third of its usual area (0.2), which covers much of a window
#endif
    hudReady = YES;
}
// On a Mac the layer's property alone shows nothing: Metal loads the HUD at its first use, and only if this variable is set by then. Later
// we load it, with the variable set. Not before someone wants it: hidden it still takes about a tenth of the processor time that Metal does.
void daisy_metal_hud(int on) {
    if (on && !hudReady) {
        tellMetal();
        hudThere = dlopen("/usr/lib/libMTLHud.dylib", RTLD_NOW | RTLD_GLOBAL) != NULL;
        if (!hudThere) fprintf(stderr, "perf: no Metal HUD before the next start: %s\n", dlerror());
    }
    os_unfair_lock_lock(&lock);
    BOOL changed = metalHUD != (on != 0);
    metalHUD = on != 0;
    NSArray *all = changed ? layers.allObjects : nil;
    os_unfair_lock_unlock(&lock);
    for (CAMetalLayer *layer in all) applyHUD(layer, on != 0);
}

static _Atomic int rateNow = 60, rateChosen, showing, screenRate = 60;
int daisy_refresh(void) {
    int chosen = rateChosen, screen = screenRate;
    if (chosen <= 60) return 60;
    return TARGET_OS_MACCATALYST && chosen < DAISY_UNCAPPED ? MAX(chosen, 60) : MAX(screen, 60);
}
double daisy_step(void) { return 1. / MIN(60, MAX(rateNow, 20)); }
int daisy_picture_due(double now, double period, const double *next) { return now >= *next - period / 2; }
void daisy_picture_shown(double now, double period, double *next) { *next = MAX(*next, now - period / 2) + period; }
#if TARGET_OS_MACCATALYST
// A Mac hands out drawables no faster than its screen shows them. A program with a higher rate leaves out the pictures the
// screen has no time for, and draws on. Only the graphics chip may hold it up: else it would draw far ahead of what is seen.
static struct { pthread_mutex_t lock; pthread_cond_t done; int waiting, drawing, since; double last, next; } ahead = {PTHREAD_MUTEX_INITIALIZER, PTHREAD_COND_INITIALIZER};
static BOOL faster(void) { return rateChosen > screenRate; }
static BOOL noRoom(void) {
    pthread_mutex_lock(&ahead.lock);
    double since = CACurrentMediaTime() - ahead.last;
    if (since > .1) ahead.waiting = ahead.drawing = 0;      // the system never said what became of them
    BOOL full = ahead.waiting >= 2 || !daisy_picture_due(CACurrentMediaTime(), 1. / screenRate, &ahead.next);      // it calls a picture done when a newer one replaces it, and still keeps the drawable
    if (full && ++ahead.since > 2 && ahead.drawing) {
        struct timespec most = {0, 50000000};
        pthread_cond_timedwait_relative_np(&ahead.done, &ahead.lock, &most);
    }
    pthread_mutex_unlock(&ahead.lock);
    return full;
}
static void count(int *what) { pthread_mutex_lock(&ahead.lock); if (*what) --*what; pthread_cond_signal(&ahead.done); pthread_mutex_unlock(&ahead.lock); }
static void showsAhead(id<MTLCommandBuffer> work, id<CAMetalDrawable> drawable) {
    pthread_mutex_lock(&ahead.lock);
    ahead.waiting++; ahead.drawing++; ahead.since = 0; ahead.last = CACurrentMediaTime();
    daisy_picture_shown(ahead.last, 1. / screenRate, &ahead.next);
    pthread_mutex_unlock(&ahead.lock);
    [drawable addPresentedHandler:^(id<MTLDrawable> d) { count(&ahead.waiting); }];
    [work addCompletedHandler:^(id<MTLCommandBuffer> d) { count(&ahead.drawing); }];
}
#endif
// Before anything else: macOS uses Metal itself for a window, and makes the one of a game that was in full screen before any code of the app runs.
__attribute__((constructor)) static void hudFirst(void) {
    @autoreleasepool { if ([NSUserDefaults.standardUserDefaults boolForKey:DaisyMetalHUDKey]) { tellMetal(); hudThere = metalHUD = YES; } }
}
int daisy_metal_hud_waits(void) { return TARGET_OS_MACCATALYST && metalHUD && !hudThere; }
id<CAMetalDrawable> daisy_next_drawable(CAMetalLayer *layer) {
#if TARGET_OS_MACCATALYST
    if (layer && layer.displaySyncEnabled == faster()) layer.displaySyncEnabled = !faster();
    if (faster() && noRoom()) return nil;
#endif
    id<CAMetalDrawable> drawable = [layer nextDrawable];
    BOOL first = NO, hud;
    os_unfair_lock_lock(&lock);
    if (layer && ![layers containsObject:layer]) {
        if (!layers) layers = [NSHashTable weakObjectsHashTable];
        [layers addObject:layer];
        first = YES;
    }
    hud = metalHUD;
    if (drawable) { width = (uint32_t)drawable.texture.width; height = (uint32_t)drawable.texture.height; }
    os_unfair_lock_unlock(&lock);
    if (first && (hud || hudReady)) applyHUD(layer, hud);
#if !TARGET_OS_SIMULATOR
    NSUInteger number = drawable.drawableID;
    double each = rateNow < DAISY_UNCAPPED ? 1. / rateNow : 0;
    [drawable addPresentedHandler:^(id<MTLDrawable> done) {
        double at = done.presentedTime;
        os_unfair_lock_lock(&lock);
        if (at <= 0) neverShown++;
        else {
            if (each && lastShown && at - lastShown > each + .003 && at - lastShown < .1) {
                lateCount++;
                double turn = lastShown + each, given = pictures[number % 16].given, ready = pictures[number % 16].ready ?: at;      // not told yet: only just done
                if (ready < turn - .004) lateReady++;
                else { lateGiven += turn - given; lateDone += ready - turn; }
            }
            if (lastShown && at > lastShown && shownCount < SHOWN) shown[shownCount++] = at - lastShown;
            lastShown = at;
        }
        os_unfair_lock_unlock(&lock);
    }];
#endif
    return drawable;
}

void daisy_show(id<MTLCommandBuffer> work, id<CAMetalDrawable> drawable) {
    showing = 1;
#if TARGET_OS_MACCATALYST
    if (faster()) showsAhead(work, drawable);
#endif
#if TARGET_OS_SIMULATOR
    [work presentDrawable:drawable];
#else
    NSUInteger number = drawable.drawableID;
    os_unfair_lock_lock(&lock);
    pictures[number % 16].number = number; pictures[number % 16].given = CACurrentMediaTime(); pictures[number % 16].ready = 0;
    os_unfair_lock_unlock(&lock);
    [work addCompletedHandler:^(id<MTLCommandBuffer> done) {
        os_unfair_lock_lock(&lock);
        if (pictures[number % 16].number == number) pictures[number % 16].ready = done.GPUEndTime;
        os_unfair_lock_unlock(&lock);
    }];
    if (rateNow >= DAISY_UNCAPPED) [work presentDrawable:drawable];
    else [work presentDrawable:drawable afterMinimumDuration:1. / rateNow - .001];      // the screen rounds it up to its next picture
#endif
}
// Rests until the next frame is due. A late frame may be caught up on by half a frame, no more. The wait is a little short:
// the screen keeps the exact time, and a program ahead of it waits for a drawable instead.
static void pace(void) {
    static double due;
    double period = .98 / rateNow, now = CACurrentMediaTime();
    due = MAX(due + period, now - period / 2);
    if (due > now) {
        static mach_timebase_info_data_t base;
        if (!base.denom) mach_timebase_info(&base);
        mach_wait_until(mach_absolute_time() + (uint64_t)((due - now) * 1e9 * base.denom / base.numer));
    }
}

void daisy_gpu_ran(double start, double end) {
    os_unfair_lock_lock(&lock);
    if (start < gpuUntil) start = gpuUntil;
    if (end > start) { gpuBusy += end - start; gpuUntil = end; }
    os_unfair_lock_unlock(&lock);
}

void daisy_frame_detail(const daisy_frame_parts *parts) { detail = *parts; }

static void *monitor(void *unused);
static void start(void) {
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
#if TARGET_OS_MACCATALYST
    [nc addObserverForName:@"NSApplicationDidResignActiveNotification" object:nil queue:nil usingBlock:^(NSNotification *n) { behind = wasBehind = 1; }];
    [nc addObserverForName:@"NSApplicationDidBecomeActiveNotification" object:nil queue:nil usingBlock:^(NSNotification *n) { behind = 0; }];
    dispatch_async(dispatch_get_main_queue(), ^{
        id app = [NSClassFromString(@"NSApplication") valueForKey:@"sharedApplication"];
        if (app && ![[app valueForKey:@"isActive"] boolValue]) behind = wasBehind = 1;
    });
#endif
    [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *n) { away = 1; }];
    [nc addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        os_unfair_lock_lock(&lock);
        lastFrame = lastShown = 0;                  // the time away is no frame
        os_unfair_lock_unlock(&lock);
        away = 0;
    }];
    dispatch_async(dispatch_get_main_queue(), ^{
        UIDevice.currentDevice.batteryMonitoringEnabled = YES;
        [NSNotificationCenter.defaultCenter postNotificationName:@"DaisyFirstFrame" object:nil];
    });
    Dl_info image;
    unsigned long size = 0;
    if (dladdr((void *)start, &image) && getsegmentdata(image.dli_fbase, "__TEXT", &size)) {
        imageStart = (uintptr_t)image.dli_fbase;
        imageSize = size;
    }
    pthread_t thread;
    if (!pthread_create(&thread, NULL, monitor, NULL)) pthread_detach(thread);
}

// A program often draws on a thread of its own, at the priority Windows gives every thread. Its jobs have the same, and when the
// system allows little power they share the cores evenly with it, although every picture waits for it. A thread that the program
// put above or below the others has another class (runtime/threads.h) and is left alone.
static _Atomic int drawFirst;
void daisy_draw_first(int on) {
    if (atomic_exchange(&drawFirst, !!on) != !!on) fprintf(stderr, "perf: drawing first: %s\n", on ? "on" : "off");
}
static void takeTurn(void) {
    static __thread int first;
    int on = drawFirst, normal = 0;
    if (!on && !first) return;
    qos_class_t class = QOS_CLASS_UNSPECIFIED;
    if (pthread_get_qos_class_np(pthread_self(), &class, &normal)) return;
    if (on && class == QOS_CLASS_USER_INITIATED && !normal) first = !pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    else if (!on) {
        if (class == QOS_CLASS_USER_INTERACTIVE) pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0);
        first = 0;
    }
}

void daisy_frame_shown(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ start(); });
    static __thread uint64_t me;
    if (!me) pthread_threadid_np(NULL, &me);
    presenting = me;
    takeTurn();
    if ((atomic_exchange(&showing, 0) || rateChosen > screenRate) && rateNow < DAISY_UNCAPPED) pace();       // DirectDraw shows a picture in several parts
    double now = CACurrentMediaTime();
    os_unfair_lock_lock(&lock);
    double took = lastFrame ? now - lastFrame : 0;
    lastFrame = now;
    if (took > 0) {
        frames[frameCount % FRAMES].at = now;
        frames[frameCount++ % FRAMES].took = took;
        if (usual && took > 1.5 * usual && took > usual + .010)
            hitches[hitchCount++ % HITCHES] = (hitch){now, took, usual, gpuBusy - gpuAtFrame, detail};
    }
    gpuAtFrame = gpuBusy;
    os_unfair_lock_unlock(&lock);
    detail = (daisy_frame_parts){0};
    atomic_fetch_add_explicit(&framesShown, 1, memory_order_relaxed);
}

// ---------------------------------------------------------------- threads: what each used, and where the busiest are

typedef struct { uint64_t id, total; thread_t port; double second, window; int priority; char name[48]; BOOL seen; } usage;
typedef struct { double at; uint32_t offset; uintptr_t system; } place;    // offset into this app's code; system: the address when it was in a library
typedef struct { uint64_t id; thread_t port; char name[48]; place recent[RECENT], window[WINDOW]; uint32_t taken, count; } watched;
static usage threads[THREADS];
static int threadCount;
static watched watch[WATCHED];

static void measureThreads(double seconds) {                      // 0: the first look, which only notes what was used before
    thread_act_array_t list;
    mach_msg_type_number_t count;
    if (task_threads(mach_task_self(), &list, &count)) return;
    for (int i = 0; i < threadCount; i++) threads[i].seen = NO;
    for (mach_msg_type_number_t i = 0; i < count; i++) {
        thread_identifier_info_data_t who;
        thread_extended_info_data_t info;
        mach_msg_type_number_t n = THREAD_IDENTIFIER_INFO_COUNT, m = THREAD_EXTENDED_INFO_COUNT;
        usage *u = NULL;
        if (!thread_info(list[i], THREAD_IDENTIFIER_INFO, (thread_info_t)&who, &n) &&
            !thread_info(list[i], THREAD_EXTENDED_INFO, (thread_info_t)&info, &m)) {
            for (int k = 0; k < threadCount && !u; k++) if (threads[k].id == who.thread_id) u = &threads[k];
            uint64_t total = info.pth_user_time + info.pth_system_time;
            BOOL known = u != NULL;
            if (!u && threadCount < THREADS) {
                u = &threads[threadCount++];
                *u = (usage){.id = who.thread_id, .port = list[i], .total = seconds > 0 ? 0 : total};
            }
            if (u) {
                u->second = (total - u->total) / 1e9;
                u->window += u->second;
                u->total = total;
                u->priority = info.pth_curpri;
                u->seen = YES;
                if (info.pth_name[0]) strlcpy(u->name, info.pth_name, sizeof u->name);
                else snprintf(u->name, sizeof u->name, "thread %llu", who.thread_id);
                if (!known) continue;                             // its right to the thread is kept in the table
            }
        }
        mach_port_deallocate(mach_task_self(), list[i]);
    }
    vm_deallocate(mach_task_self(), (vm_address_t)list, count * sizeof *list);
    int kept = 0;
    for (int i = 0; i < threadCount; i++) {
        if (threads[i].seen) { threads[kept++] = threads[i]; continue; }
        for (int w = 0; w < WATCHED; w++) if (watch[w].id == threads[i].id) watch[w].port = MACH_PORT_NULL;
        mach_port_deallocate(mach_task_self(), threads[i].port);
    }
    threadCount = kept;
}
static void chooseThreads(void) {                  // the one that shows the frames, and those that used the most in the last second
    uint64_t me, chosen[WATCHED] = {0};
    pthread_threadid_np(NULL, &me);
    for (int w = 0; w < WATCHED; w++) {
        usage *best = NULL;
        for (int i = 0; i < threadCount; i++) {
            usage *u = &threads[i];
            BOOL taken = u->id == me || u->second < .005;         // under half a percent there is nothing to show
            for (int k = 0; k < w; k++) taken |= chosen[k] == u->id;
            if (!w && u->id == presenting) { best = u; break; }
            if (!taken && (!best || u->second > best->second)) best = u;
        }
        uint64_t before = watch[w].id;
        watch[w].count = 0;
        watch[w].id = chosen[w] = best ? best->id : 0;
        watch[w].port = best ? best->port : MACH_PORT_NULL;
        if (best) strlcpy(watch[w].name, best->name, sizeof watch[w].name);
        if (before != watch[w].id) watch[w].taken = 0;
    }
}

static BOOL inside(uintptr_t pc) { return pc - imageStart < imageSize; }
static BOOL look(thread_t port, double now, place *out) {
#ifdef __arm64__
    arm_thread_state64_t state;
    mach_msg_type_number_t n = ARM_THREAD_STATE64_COUNT;
    if (thread_get_state(port, ARM_THREAD_STATE64, (thread_state_t)&state, &n)) return NO;
    uintptr_t pc = arm_thread_state64_get_pc(state);
    place p = {now, 0, 0};
    if (inside(pc)) p.offset = (uint32_t)(pc - imageStart);
    else {
        // system code: the first of our own functions up its stack says what the call was for
        enum { ADDRESS = 39 };
        p.system = pc;
        uintptr_t caller = arm_thread_state64_get_lr(state) & ((1ull << ADDRESS) - 1), frame = arm_thread_state64_get_fp(state);
        for (int depth = 0; depth < 24; depth++) {
            if (inside(caller)) { p.offset = (uint32_t)(caller - imageStart); break; }
            uintptr_t pair[2];
            vm_size_t got = 0;
            if (!frame || frame & 7 || vm_read_overwrite(mach_task_self(), frame, sizeof pair, (vm_address_t)pair, &got) || got != sizeof pair) break;
            if (pair[0] <= frame) break;
            frame = pair[0];
            caller = pair[1] & ((1ull << ADDRESS) - 1);
        }
    }
    *out = p;
    return YES;
#else
    return NO;
#endif
}
static void sample(watched *w, double now) {
    place p;
    if (!look(w->port, now, &p)) return;
    w->recent[w->taken++ % RECENT] = p;
    if (w->count < WINDOW) w->window[w->count++] = p;
}

static int byPlace(const void *a, const void *b) {
    const place *x = a, *y = b;
    if (x->system != y->system) return x->system < y->system ? -1 : 1;
    return x->offset < y->offset ? -1 : x->offset > y->offset;
}
typedef struct { uint32_t offset, count; const char *system; } spot;
static int byCount(const void *a, const void *b) { return (int)((const spot *)b)->count - (int)((const spot *)a)->count; }
// "offset*count", most first; "offset<function>*count" when it was in a system function called from there
static void places(const char *title, place *all, uint32_t n, uint32_t most) {
    static spot spots[WINDOW];
    uint32_t used = 0;
    if (n > WINDOW) n = WINDOW;
    qsort(all, n, sizeof *all, byPlace);
    uintptr_t last = 0;
    const char *name = NULL;
    for (uint32_t i = 0; i < n; i++) {
        if (all[i].system != last) {
            Dl_info info;
            last = all[i].system;
            name = !last ? NULL : dladdr((void *)last, &info) && info.dli_sname ? info.dli_sname : "system";
        }
        uint32_t k = 0;
        while (k < used && !(spots[k].offset == all[i].offset && spots[k].system == name)) k++;
        if (k == used) spots[used++] = (spot){all[i].offset, 0, name};
        spots[k].count++;
    }
    qsort(spots, used, sizeof *spots, byCount);
    static char line[24576];
    size_t at = snprintf(line, sizeof line, "%s", title);
    uint32_t rest = 0;
    for (uint32_t i = 0; i < used; i++) {
        if (i >= most || at > sizeof line - 160) { rest += spots[i].count; continue; }
        at += snprintf(line + at, sizeof line - at, spots[i].system ? " %x<%.80s>*%u" : " %x%.0s*%u", spots[i].offset, spots[i].system ?: "", spots[i].count);
    }
    if (rest) at += snprintf(line + at, sizeof line - at, " others*%u", rest);
    fprintf(stderr, "%s\n", line);
}

// ---------------------------------------------------------------- what took long in our own functions

enum { EVENTS = 128, NOTES = 16, SPOTS = 32, KINDS = 24, TOLD = 6 };
typedef struct { uint64_t thread, key, holder, last; const char *call; place at[SPOTS]; uint32_t n; } note;     // about a wait for a lock while it lasts
typedef struct { slow_event e; char thread[48], held[160]; place at[SPOTS]; uint32_t n; } happened;
static note notes[NOTES];
static uint32_t noteCount;
static happened events[EVENTS];
static uint32_t eventCount;
static struct { char what[64], who[160]; int lock; uint32_t times; double sum, most; } sums[KINDS];     // of these five seconds
static int sumCount;

static usage *threadOf(uint64_t id) { for (int i = 0; i < threadCount; i++) if (threads[i].id == id) return &threads[i]; return NULL; }
static void nameThread(char *s, size_t cap, uint64_t id) {
    usage *u = threadOf(id);
    if (u) strlcpy(s, u->name, cap); else snprintf(s, cap, "thread %llu", id);      // it began less than a second ago
}
// w_KERNEL32_VirtualAlloc is VirtualAlloc, w_ID3D12Device_CreateHeap is ID3D12Device::CreateHeap
static void nameCall(char *s, size_t cap, const char *name) {
    const char *in = strncmp(name, "w_", 2) ? NULL : name + 2, *at = in ? strchr(in, '_') : NULL;
    for (const char *more; at && at[1] >= '0' && at[1] <= '9' && (more = strchr(at + 1, '_')); at = more) {}     // xinput1_4, ws2_32
    if (!at) strlcpy(s, name, cap);
    else if (in[0] == 'I' && in[1] >= 'A' && in[1] <= 'Z') snprintf(s, cap, "%.*s::%s", (int)(at - in), in, at + 1);
    else strlcpy(s, at + 1, cap);
}
static void forgetSlow(void) { static slow_event e[64]; while (pe2_slow_events(e, 64) == 64) {} sumCount = 0; }     // the time away
static void watchSlow(double now) {
    slow_wait w[8];
    int n = pe2_slow_waits(w, 8);
    for (int i = 0; i < n; i++) {
        note *k = NULL;
        for (int j = 0; j < NOTES && !k; j++) if (notes[j].thread == w[i].thread && notes[j].key == w[i].key) k = &notes[j];
        if (!k) *(k = &notes[noteCount++ % NOTES]) = (note){.thread = w[i].thread, .key = w[i].key};
        if (w[i].holder) { k->holder = w[i].holder; k->last = w[i].last; }
        if (w[i].call) k->call = w[i].call;
        usage *u = w[i].last ? threadOf(w[i].last) : NULL;
        if (u && u->port && k->n < SPOTS && look(u->port, now, &k->at[k->n])) k->n++;
    }
    static slow_event e[64];
    n = pe2_slow_events(e, 64);
    for (int i = 0; i < n; i++) {
        happened *h = &events[eventCount++ % EVENTS];
        *h = (happened){.e = e[i]};
        nameThread(h->thread, sizeof h->thread, e[i].thread);
        for (int j = 0; e[i].lock && j < NOTES; j++) if (notes[j].thread == e[i].thread && notes[j].key == e[i].key && notes[j].holder) {
            char first[48], last[48], call[64] = "";
            nameThread(first, sizeof first, notes[j].holder);
            nameThread(last, sizeof last, notes[j].last);
            if (notes[j].call) nameCall(call, sizeof call, notes[j].call);
            BOOL more = notes[j].last != notes[j].holder;
            snprintf(h->held, sizeof h->held, "%s%s%s%s%s", first, more ? ", which waited for one of " : "", more ? last : "", *call ? ", in " : "", call);
            memcpy(h->at, notes[j].at, sizeof h->at);
            h->n = notes[j].n;
        }
        char what[64];
        if (e[i].lock) strlcpy(what, h->thread, sizeof what); else nameCall(what, sizeof what, e[i].what);
        int s = 0;
        while (s < sumCount && (sums[s].lock != e[i].lock || strcmp(sums[s].what, what))) s++;
        if (s == KINDS) continue;
        if (s == sumCount) { memset(&sums[s], 0, sizeof *sums); strlcpy(sums[s].what, what, sizeof sums[s].what); sums[s].lock = e[i].lock; sumCount++; }
        sums[s].times++;
        sums[s].sum += e[i].took;
        if (e[i].took > sums[s].most) { sums[s].most = e[i].took; strlcpy(sums[s].who, e[i].lock ? h->held : h->thread, sizeof sums[s].who); }
    }
}
// beside a hitch: the longest of them that lasted into the frame
static void printSlow(double from, double to) {
    BOOL told[EVENTS] = {NO};
    for (int k = 0; k < TOLD; k++) {
        int best = -1;
        double most = .004;
        for (int i = 0; i < (int)MIN(eventCount, EVENTS); i++) {
            double within = MIN(to, events[i].e.at) - MAX(from, events[i].e.at - events[i].e.took);
            if (!told[i] && within > most) { most = within; best = i; }
        }
        if (best < 0) return;
        told[best] = YES;
        happened *h = &events[best];
        char what[64], line[400];
        if (!h->e.lock) {
            nameCall(what, sizeof what, h->e.what);
            fprintf(stderr, "perf:   call: %s took %.0f ms on %s\n", what, 1e3 * h->e.took, h->thread);
            continue;
        }
        size_t at = snprintf(line, sizeof line, "perf:   lock: %s waited %.0f ms for %s", h->thread, 1e3 * h->e.took, h->e.what);
        if (*h->held) snprintf(line + at, sizeof line - at, " held by %s%s", h->held, h->n ? "; there:" : "");
        if (h->n) places(line, h->at, h->n, 6); else fprintf(stderr, "%s\n", line);
    }
}
static void reportSlow(void) {
    for (int lock = 0; lock < 2; lock++) {
        char line[1400];
        size_t at = 0;
        for (int k = 0; k < TOLD; k++) {
            int best = -1;
            for (int i = 0; i < sumCount; i++) if (sums[i].lock == lock && sums[i].times && (best < 0 || sums[i].sum > sums[best].sum)) best = i;
            if (best < 0) break;
            at += snprintf(line + at, sizeof line - at, "%s %s %u times, %.0f ms, longest %.0f%s%s", k ? ";" : "", sums[best].what, sums[best].times, 1e3 * sums[best].sum, 1e3 * sums[best].most,
                           !*sums[best].who ? "" : lock ? " held by " : " on ", sums[best].who);
            sums[best].times = 0;
            if (at > sizeof line - 260) break;
        }
        if (at) fprintf(stderr, "perf: slow %s:%s\n", lock ? "locks" : "calls", line);
    }
    sumCount = 0;
}

// ---------------------------------------------------------------- the monitor

static double logTime(double now) {
#ifdef DAISY_IOS_DIAGNOSTICS
    return daisy_logs_time();
#else
    static double first;
    if (!first) first = now;
    return now - first;
#endif
}
static int byValue(const void *a, const void *b) { double x = *(double *)a, y = *(double *)b; return x < y ? -1 : x > y; }
static double part(const double *sorted, uint32_t n, double share) { return n ? sorted[(uint32_t)(share * (n - 1) + .5)] : 0; }

typedef struct { struct rusage_info_v6 use; double at, gpu; uint64_t frame; } mark;
typedef struct { double seconds, busy, fast, ghz, fastGHz, slowGHz, queued, instructions, gpu; uint32_t n; double *times; } span;
// what the process did between a mark and now; moves the mark
static span since(mark *m, double now, double *times) {
    struct rusage_info_v6 u = {0};
    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    proc_pid_rusage(getpid(), RUSAGE_INFO_V6, (rusage_info_t *)&u);
    double s = 1e-9 * tb.numer / tb.denom;
    span r = {.seconds = now - m->at, .times = times};
    struct rusage_info_v6 *b = &m->use;
    double cycles = u.ri_cycles - b->ri_cycles, fastCycles = u.ri_pcycles - b->ri_pcycles;
    r.busy = s * (u.ri_user_time + u.ri_system_time - b->ri_user_time - b->ri_system_time);
    r.fast = s * (u.ri_user_ptime + u.ri_system_ptime - b->ri_user_ptime - b->ri_system_ptime);
    r.queued = MAX(0, s * (u.ri_runnable_time - b->ri_runnable_time) - r.busy);
    r.ghz = r.busy > 0 ? cycles / r.busy / 1e9 : 0;
    r.fastGHz = r.fast > 0 ? fastCycles / r.fast / 1e9 : 0;
    r.slowGHz = r.busy > r.fast ? (cycles - fastCycles) / (r.busy - r.fast) / 1e9 : 0;
    r.instructions = u.ri_instructions - b->ri_instructions;
    os_unfair_lock_lock(&lock);
    uint64_t from = MAX(m->frame, frameCount > FRAMES ? frameCount - FRAMES : 0);
    for (uint64_t i = from; i < frameCount; i++) times[r.n++] = frames[i % FRAMES].took;
    r.gpu = gpuBusy - m->gpu;
    m->gpu = gpuBusy;
    m->frame = frameCount;
    os_unfair_lock_unlock(&lock);
    m->use = u;
    m->at = now;
    qsort(times, r.n, sizeof *times, byValue);
    return r;
}

// What holds the frame rate. A thread that only waits in a loop looks busy too, so a rate the screen or the program
// chose is recognized first.
static const char *limitOf(double fps, double gpuShare, double threadShare, int thermal) {
    if (fabs(fps - 30) < .8) return "30 fps cap";
    if (rateNow == 40 && fabs(fps - 40) < 1) return "40 fps cap";
    if (fabs(fps - 60) < 1.5) return "60 fps cap";
    if (rateNow == 120 && fabs(fps - 120) < 3) return "120 fps cap";
    if (rateNow > 60 && !TARGET_OS_MACCATALYST && fps > .97 * screenRate) return "the screen";
    if (gpuShare > .85) return thermal > 1 ? "graphics, hot" : "graphics";
    if (threadShare > .85) return thermal > 1 ? "processor, hot" : "processor";
    return "waiting";
}
// The next size for a program that draws `lines` and kept the graphics chip busy for this share of the last five seconds.
// Down at once when it cannot keep up or memory runs out; up only after a calm quarter of a minute, because each change
// makes the program build its pictures again. A step up that had to be taken back is tried again later and later.
// Steps down are only worth it if a frame then takes less. An iPhone or iPad that runs out of power slows its graphics
// chip, and a game that is not held back by its picture does not gain either: after two steps for nothing the size from
// before them is back, and stays for two minutes, then for longer.
int daisy_next_lines(int lines, int most, double busy, double fps, uint32_t free_mb, daisy_steps *s) {
    static const int step[] = {480, 540, 600, 660, 720, 810, 900, 1080};
    enum { N = sizeof step / sizeof *step };
    int at = 0;
    while (at < N - 1 && step[at + 1] <= lines) at++;
    if (s->hold > 0) { s->hold--; return lines; }
    int full = free_mb && free_mb < 200;
    double took = fps > 0 ? busy / fps : 0;
    if (s->before > 0) {
        s->vain = took > .95 * s->before ? s->vain + 1 : 0;
        s->before = 0;
        if (s->vain == 2 && !full) {
            s->vain = 0; s->calm = 0; s->hold = 1;
            s->rest = s->again = s->again ? MIN(s->again * 2, 240) : 24;
            return s->from;
        }
    }
    if (s->rest > 0 && s->rest-- && busy > .88 && !full) { s->calm = MIN(s->calm, 0); return lines; }
    if (busy <= .88 || full) s->vain = 0;
    if (busy > .88 || full) {
        if (!full) { if (!s->vain) s->from = lines; if (at) s->before = took; }
        if (s->wait) s->calm = -(s->wait = MIN(s->wait * 2, 60)); else s->calm = 0;
        s->hold = 1;
        return at ? step[at - 1] : lines;
    }
    if (busy > .55 || fps < 25 || (free_mb && free_mb < 700)) { s->calm = MIN(s->calm, 0); return lines; }
    if (++s->calm < 3 || at == N - 1 || step[at + 1] > most) return lines;
    s->calm = 0; s->hold = 1;
    if (!s->wait) s->wait = 6;
    return step[at + 1];
}
// A few long frames, as after a load, say nothing of the rate the others hold. Many of them do.
double daisy_steady_fps(const double *took, uint32_t n) {
    double sum = 0;
    n -= n / 10;
    for (uint32_t i = 0; i < n; i++) sum += took[i];
    return sum > 0 ? n / sum : 0;
}
// The next rate for a program held to `rate`. Ten seconds below it bring it down to one that was reached; a quarter of a
// minute with room for a higher one takes it up. A rise that had to be taken back soon is tried again later and later.
// Before the first rise a low rate is most likely the program loading, so that does not count as one taken back.
int daisy_next_rate(int rate, int forty, double fps, double work, daisy_pace *s) {
    static const int step[] = {60, 40, 30};
    s->since++;
    if (fps < 12) return rate;                      // it loads: that tells nothing about the frames to come
    if (s->hold > 0) { s->hold--; return rate; }
    if (fps < .88 * rate && rate > 30) {
        if (++s->low < 2) return rate;
        s->low = 0; s->hold = 1;
        s->wait = !s->rose || s->since > 6 ? 0 : MAX(6, MIN(s->wait * 2, 60));
        s->calm = -s->wait;
        for (int i = 0; i < 3; i++) if (step[i] < rate && (step[i] != 40 || forty) && fps > .88 * step[i]) return step[i];
        return 30;
    }
    s->low = 0;
    for (int i = 0; i < 3 && step[i] > rate; i++) if ((step[i] != 40 || forty) && work < 800. / step[i]) {
        if (++s->calm < 3) return rate;
        s->calm = 0; s->hold = 1; s->since = 0; s->rose = 1;
        return step[i];
    }
    s->calm = MIN(s->calm, 0);
    return rate;
}
void daisy_set_rate(int rate) {
    screenRate = (int)UIScreen.mainScreen.maximumFramesPerSecond ?: 60;
    rateChosen = rate;
    rateNow = rate ? rate : MIN(rateNow, 60);
}
static _Atomic int linesNow = DAISY_LINES, linesChosen, linesMost = 900, linesUsed, linesTold, linesKept;
static void useLines(int n) {
    if (n == linesNow || linesKept) return;
    linesNow = n;
    dispatch_async(dispatch_get_main_queue(), ^{ [NSNotificationCenter.defaultCenter postNotificationName:@"DaisyResolutionChanged" object:nil]; });
}
int daisy_lines(void) { linesUsed = 1; return linesNow; }
int daisy_lines_most(void) { return MIN(linesChosen ?: DAISY_LINES_MOST, linesMost); }
int daisy_lines_told(void) { linesTold = 1; return linesChosen ? linesNow : 0; }     // runtime/modes.h
int daisy_lines_used(void) { return linesUsed || linesTold; }
int daisy_lines_fixed(void) { return linesKept || (linesTold && !linesUsed); }
int daisy_line_choices(int screen, int *o) {
    static const int all[] = {540, 720, 900, 1080, 1440, 2160};
    int n = 0;
    o[n++] = 0;
    for (int i = 0; i < 6; i++) if (all[i] < screen) o[n++] = all[i];
    o[n++] = DAISY_LINES_SCREEN;
    return n;
}
void daisy_keep_lines(int lines) {
    if (linesKept) return;
    if (lines) useLines(lines);
    linesKept = 1;
    fprintf(stderr, "perf: resolution: stays at %d lines, the program did not take a new size\n", linesNow);
}
void daisy_set_lines(int lines, int most) {
    if (lines == DAISY_LINES_SCREEN) lines = most;
    BOOL changed = lines != linesChosen;
    linesChosen = lines;
    linesMost = most;
    if (lines) useLines(MIN(lines, most)); else if (changed || linesNow > most) useLines(MIN(DAISY_LINES, most));
}

// Graphics memory counts against the same limit as the program's own.
static void memoryKinds(void) {
    task_vm_info_data_t vm = {0};
    mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &n);
    static id<MTLDevice> device;
    if (!device) device = MTLCreateSystemDefaultDevice();
    fprintf(stderr, "perf: memory: %llu MB graphics (%llu MB of it Metal resources), %llu MB everything else, %llu MB of that compressed\n", vm.ledger_tag_graphics_footprint >> 20,
            (uint64_t)device.currentAllocatedSize >> 20, (vm.phys_footprint - MIN(vm.phys_footprint, (uint64_t)vm.ledger_tag_graphics_footprint)) >> 20, vm.compressed >> 20);
#if !TARGET_OS_MACCATALYST
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{      // a call for each of some 9,000 parts
        char line[1000];
        vmf_use use;
        vmf_count(&use);
        vmf_use_text(line, sizeof line, &use);
        fprintf(stderr, "perf: %s\n", line);
        w64_files_text(line, sizeof line);
        if (*line) fprintf(stderr, "perf: %s\n", line);
    });
#endif
}
static void memoryNow(uint32_t *used, uint32_t *left) {
    task_vm_info_data_t vm = {0};
    mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &n);
    *used = (uint32_t)(vm.phys_footprint >> 20);
#if TARGET_OS_MACCATALYST
    *left = 0;
#else
    *left = (uint32_t)(os_proc_available_memory() >> 20);
#endif
}

static void readSecond(mark *m, double now) {
    static double times[FRAMES];
    span s = since(m, now, times);
    double most = 0;
    for (int i = 0; i < threadCount; i++) most = MAX(most, threads[i].second);
    daisy_perf_stats t = {0};
    memoryNow(&t.memory, &t.available);
    t.thermal = (int)NSProcessInfo.processInfo.thermalState;
    t.cores = s.busy / s.seconds;
    t.ghz = s.ghz;
    if (s.n) {
        double sum = 0;
        for (uint32_t i = 0; i < s.n; i++) sum += s.times[i];
        t.frame = 1e3 * sum / s.n;
        t.fps = s.n / sum;
        t.gpu = 1e3 * s.gpu / s.n;
        t.thread = 1e3 * most / s.n;
    }
    t.limit = s.n ? limitOf(t.fps, s.gpu / s.seconds, most / s.seconds, t.thermal) : "no frames";
    static double recent[FRAMES];
    uint32_t n = 0;
    os_unfair_lock_lock(&lock);
    usual = part(s.times, s.n, .5);
    t.width = width;
    t.height = height;
    for (uint64_t i = frameCount; i-- > 0 && n < FRAMES - 1 && now - frames[i % FRAMES].at < 10;) recent[n++] = frames[i % FRAMES].took;
    t.count = (int)MIN(n, DAISY_GRAPH);
    for (int i = 0; i < t.count; i++) t.times[t.count - 1 - i] = 1e3 * recent[i];
    qsort(recent, n, sizeof *recent, byValue);
    double low = part(recent, n, .99);
    t.low = low > 0 ? 1 / low : 0;
    stats = t;
    os_unfair_lock_unlock(&lock);
}
void daisy_perf_read(daisy_perf_stats *out) {
    os_unfair_lock_lock(&lock);
    *out = stats;
    os_unfair_lock_unlock(&lock);
    if (!out->limit) out->limit = "starting";
}

static void printHitches(void) {
    static uint32_t printed, left = 400;
    hitch h[HITCHES];
    os_unfair_lock_lock(&lock);
    uint32_t n = MIN(hitchCount - printed, HITCHES);
    for (uint32_t i = 0; i < n; i++) h[i] = hitches[(hitchCount - n + i) % HITCHES];
    printed = hitchCount;
    os_unfair_lock_unlock(&lock);
    for (uint32_t i = 0; i < n && left; i++, left--) {
        const daisy_frame_parts *p = &h[i].parts;
        fprintf(stderr, "perf: hitch +%.1fs %.0f ms, usually %.0f: shaders %.0f, pipelines %.0f, uploads %.0f, screen %.0f, draws %.0f, files %.0f, idle %.0f, clock %.0f; "
                "ran %.0f; GPU %.0f; %u draws, %u passes, %u uploads of %u KB, %u textures, %u pipelines\n",
                logTime(h[i].at), 1e3 * h[i].took, 1e3 * h[i].usual, 1e3 * p->shaders, 1e3 * p->pipelines, 1e3 * p->uploads, 1e3 * p->screen, 1e3 * p->draws,
                1e3 * p->files, 1e3 * p->idle, 1e3 * p->clock, 1e3 * p->running, 1e3 * h[i].gpu, p->calls, p->passes, p->upload_count, p->upload_kb, p->textures, p->new_pipelines);
        printSlow(h[i].at - h[i].took, h[i].at);
        for (int w = 0; w < WATCHED; w++) {
            static place during[RECENT];
            uint32_t k = 0;
            for (uint32_t j = 0; j < MIN(watch[w].taken, RECENT); j++) {
                place q = watch[w].recent[j];
                if (q.at > h[i].at - h[i].took && q.at <= h[i].at) during[k++] = q;
            }
            char title[80];
            snprintf(title, sizeof title, "perf:   %s was at", watch[w].name);
            if (watch[w].id && k) places(title, during, k, 12);
        }
    }
}

static void report(mark *m, double now, uint32_t hitchesNow) {
    static double times[FRAMES], screen[SHOWN], best;
    static int left = 300, windows;
    span s = since(m, now, times);
    os_unfair_lock_lock(&lock);
    uint32_t n = shownCount, lost = neverShown, w = width, h = height, late = lateCount, ready = lateReady;
    double given = lateGiven, ended = lateDone;
    lateCount = lateReady = 0; lateGiven = lateDone = 0;
    memcpy(screen, shown, n * sizeof *shown);
    shownCount = neverShown = 0;
    os_unfair_lock_unlock(&lock);
    qsort(screen, n, sizeof *screen, byValue);
    int thermal = (int)NSProcessInfo.processInfo.thermalState;
    usage *top[8] = {0};
    for (int i = 0; i < threadCount; i++) {
        usage *u = &threads[i];
        for (int k = 0; k < 8 && u; k++) if (!top[k] || u->window > top[k]->window) { usage *was = top[k]; top[k] = u; u = was; }
    }
    double most = top[0] ? top[0]->window : 0, median = part(times, s.n, .5), sum = 0;
    for (uint32_t i = 0; i < s.n; i++) sum += times[i];
    double fps = sum > 0 ? s.n / sum : 0;
    fprintf(stderr, "perf: +%.1fs %.1f fps, limited by: %s | frame ms p50 %.1f p95 %.1f p99 %.1f worst %.0f | on screen p50 %.1f p95 %.1f p99 %.1f, %u never shown | GPU %.1f | %ux%u | %u hitches\n",
            logTime(now), fps, s.n ? limitOf(fps, s.gpu / s.seconds, most / s.seconds, thermal) : "no frames", 1e3 * median, 1e3 * part(times, s.n, .95), 1e3 * part(times, s.n, .99),
            1e3 * part(times, s.n, 1), 1e3 * part(screen, n, .5), 1e3 * part(screen, n, .95), 1e3 * part(screen, n, .99), lost, s.n ? 1e3 * s.gpu / s.n : 0, w, h, hitchesNow);
    if (late > ready) fprintf(stderr, "perf: pictures: %u came late, %u of them were ready in time; the others were handed over %.1f ms before their turn and done %.1f ms after it\n",
                              late, ready, given * 1e3 / (late - ready), ended * 1e3 / (late - ready));
    else if (late) fprintf(stderr, "perf: pictures: %u came late, %u of them were ready in time\n", late, ready);
    double each = 1e3 / MAX(s.n, 1);
    fprintf(stderr, "perf: processor: %.2f GHz on average (fast cores %.2f for %.0f%% of the time, others %.2f); %.1f cores busy, %.1f ms/frame queued for one; %.0f M instructions/frame\n",
            s.ghz, s.fastGHz, s.busy > 0 ? 100 * s.fast / s.busy : 0, s.slowGHz, s.busy / s.seconds, each * s.queued, s.instructions / 1e6 / MAX(s.n, 1));
    char line[1024];
    size_t at = snprintf(line, sizeof line, "perf: threads, ms/frame:");
    for (int k = 0; k < 8 && top[k] && top[k]->window * each > .2; k++)
        at += snprintf(line + at, sizeof line - at, "%s %s %.1f (priority %d)", k ? "," : "", top[k]->name, each * top[k]->window, top[k]->priority);
    fprintf(stderr, "%s\n", line);
    uint32_t used, available;
    memoryNow(&used, &available);
    UIDevice *device = UIDevice.currentDevice;
    fprintf(stderr, "perf: device: %u MB used, %u more allowed; thermal %d%s; battery %.0f%%%s\n", used, available, thermal,
            NSProcessInfo.processInfo.lowPowerModeEnabled ? ", low power mode" : "", 100 * device.batteryLevel,
            device.batteryState == UIDeviceBatteryStateCharging || device.batteryState == UIDeviceBatteryStateFull ? ", charging" : "");
    reportSlow();
    memoryKinds();
    static daisy_steps steps;
    static daisy_pace paces;
    static int forty = 1;
    BOOL judged = !atomic_exchange(&wasBehind, behind);          // many programs slow themselves down behind another one
    if (!rateChosen && judged && s.n >= 15) {
        double seen = part(screen, n, .5);
        if (rateNow == 40 && fps > 30 && seen > 0 && fabs(seen - .025) > .003) forty = 0;    // this screen shows it unevenly
        int was = rateNow, next = daisy_next_rate(was, forty, fps < 12 ? fps : daisy_steady_fps(times, s.n), 1e3 * MAX(most, s.gpu) / s.n, &paces);
        if (next == 40 && !forty) next = 30;
        if (next != was) { fprintf(stderr, "perf: frame rate: held at %d, was %d\n", next, was); rateNow = next; steps.calm = 0; }
    }
    if (linesUsed && !linesChosen && !linesKept && s.n >= 15) {     // three frames a second: a scene this slow needs it most
        int was = linesNow, next = daisy_next_lines(was, MIN(linesMost, TARGET_OS_MACCATALYST ? DAISY_LINES_MOST : 900), s.gpu / s.seconds, fps, available, &steps);
        if (next != was) fprintf(stderr, "perf: resolution: %d lines, was %d (graphics busy %.0f%% of the time)\n", next, was, 100 * s.gpu / s.seconds);
        useLines(next);
    }
    static double before[3];
    double waits[3];
    pe2_spin_times(waits);
    const char *state[] = {"none", "off", "on"};
    fprintf(stderr, "perf: rests: waiting threads %s, %.1f ms/frame in such loops, %.0f rests/frame, late %.2f ms on average; between frames %s\n", state[pe2_resting(1)+1],
            each * (waits[0] - before[0]), (waits[1] - before[1]) / MAX(s.n, 1), waits[1] > before[1] ? 1e3 * (waits[2] - before[2]) / (waits[1] - before[1]) : 0, state[pe2_resting(0)+1]);
    memcpy(before, waits, sizeof waits);
    // Where the busiest threads were: in every slow stretch, and now and then in a good one to compare with. The best
    // median forgets slowly, so a fast menu does not make the whole game look slow.
    if (median > 0) best = best > 0 ? MIN(best * 1.05, median) : median;
    BOOL slow = s.n && (median > 1.12 * best || part(times, s.n, .95) > 1.4 * best);
    if (left > 0 && (slow || windows % 24 == 2)) {
        left--;
        for (int i = 0; i < WATCHED; i++) if (watch[i].id && watch[i].count) {
            char title[96];
            snprintf(title, sizeof title, "perf: %u samples (%s) of %s:", watch[i].count, slow ? "slow" : "usual", watch[i].name);
            places(title, watch[i].window, watch[i].count, 90);
        }
    }
    windows++;
    for (int i = 0; i < threadCount; i++) threads[i].window = 0;
}

static void *monitor(void *unused) {
    pthread_setname_np("daisy.monitor");
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    static double times[FRAMES];
    static mark second, window;
    uint32_t hitchesBefore = 0;
    int ticks = 0;
    double now = CACurrentMediaTime();
    BOOL fresh = YES;
    for (;;) {
        @autoreleasepool {
            if (away) { usleep(250000); fresh = YES; continue; }
            if (fresh) {                                  // the first look, or back from the background: count from here
                now = CACurrentMediaTime();
                since(&second, now, times); since(&window, now, times);
                measureThreads(0);
                for (int i = 0; i < threadCount; i++) threads[i].window = 0;
                forgetSlow();
                ticks = 0; fresh = NO;
            }
            usleep(10000);
            now = CACurrentMediaTime();
            for (int w = 0; w < WATCHED; w++) if (watch[w].port) sample(&watch[w], now);
            watchSlow(now);
            printHitches();
            if (now - second.at < 1) continue;
            measureThreads(now - second.at);
            readSecond(&second, now);
            if (++ticks % 5 == 0) {
                os_unfair_lock_lock(&lock);
                uint32_t count = hitchCount;
                os_unfair_lock_unlock(&lock);
                report(&window, now, count - hitchesBefore);
                hitchesBefore = count;
            }
            if (ticks % 5 == 0 || ticks == 1) chooseThreads();
        }
    }
    return NULL;
}
