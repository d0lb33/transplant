// Slow functions of Windows and locks (runtime/slow.h), and what the app's monitor writes about them (test_slow_log.py).
#import <UIKit/UIKit.h>
#import "../../ios/PerfMonitor.h"
#define SLOW_HERE
#include "../../runtime/slow.h"
#include "../../w64/slim_lock.h"
#include <assert.h>
#include <unistd.h>

static __attribute__((noinline)) void busy(double ms) { double end = CACurrentMediaTime() + ms / 1e3; while (CACurrentMediaTime() < end) {} }
static void call(const char *name, double ms) { SLOW_CALL(name, slow_kind(name), busy(ms)); }
static void inProgram(double ours, double program) { SLOW_ENTER(); SLOW_IN(); busy(program); call("w_KERNEL32_CloseHandle", ours); SLOW_LEAVE(); }
static int near(double a, double b) { return a > b - .0005 && a < b + .012; }

static pthread_mutex_t section;
static uint64_t slim;
static volatile int step;
static uint64_t me;
static void *holder(void *p) {
    pthread_setname_np("game loader"); pthread_threadid_np(NULL, &me);
    if (p) slim_lock(&slim, 0); else pthread_mutex_lock(&section);
    step = 1; call("w_KERNEL32_VirtualAlloc", 60);
    if (p) slim_unlock(&slim, 0); else pthread_mutex_unlock(&section);
    return NULL;
}
static void *shortLived(void *p) { call("w_KERNEL32_CloseHandle", .1); assert(slow_t); *(slow_thread **)p = slow_t; return NULL; }

static void recorder(void) {
    slow_event e[64]; slow_wait w[8]; pthread_t t; double s[4];
    call("w_KERNEL32_CloseHandle", 1); slow_frame(s);
    call("w_KERNEL32_VirtualAlloc", 20); call("w_KERNEL32_CloseHandle", 1); call("w_KERNEL32_WaitForSingleObject", 10); call("w_KERNEL32_Sleep", 8); call("w_KERNEL32_ReadFile", 7);
    call("w_IDXGISwapChain_Present", 6); call("w_KERNEL32_SleepConditionVariableSRW", 6);
    int n = pe2_slow_events(e, 64);
    assert(n == 2 && !strcmp(e[0].what, "w_KERNEL32_VirtualAlloc") && near(e[0].took, .020) && !e[0].lock && !strcmp(e[1].what, "w_KERNEL32_ReadFile"));
    assert(near(CACurrentMediaTime() - e[1].at, .012) && !pe2_slow_events(e, 64));
    slow_frame(s);
    assert(near(s[0], .016) && near(s[1], .008) && near(s[2], .007) && s[3] > .03);
    // the program's own time is not the call's, but a call of ours in there is
    SLOW_CALL("w_USER32_DispatchMessageW", 0, busy(1); inProgram(1, 30));
    assert(!pe2_slow_events(e, 64));
    SLOW_CALL("w_USER32_DispatchMessageW", 0, busy(7); inProgram(9, 30));
    n = pe2_slow_events(e, 64);
    assert(n == 2 && near(e[0].took, .009) && near(e[1].took, .007) && !strcmp(e[1].what, "w_USER32_DispatchMessageW"));
    puts("calls ok");
    for (int k = 0; k < 2; k++) {
        step = 0; pthread_create(&t, NULL, holder, k ? "slim" : NULL); while (!step) usleep(100);
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{ if (k) { slim_lock(&slim, 1); slim_unlock(&slim, 1); } else { SLOW_LOCK(&section, "a critical section", pthread_mutex_lock(&section)); pthread_mutex_unlock(&section); }
            dispatch_semaphore_signal(done); });
        usleep(25000); slow_wait x[8]; int m = pe2_slow_waits(x, 8);
        assert(m == 1 && x[0].holder == me && x[0].last == me && !strcmp(x[0].call, "w_KERNEL32_VirtualAlloc"));
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER); pthread_join(t, NULL);
        n = pe2_slow_events(e, 64); int lock = e[0].lock ? 0 : 1;
        assert(n == 2 && e[lock].lock && e[lock].key == x[0].key && e[lock].thread == x[0].thread && e[lock].took > .02 && !pe2_slow_waits(w, 8));
    }
    puts("locks ok");
    slow_thread *a = NULL, *b = NULL;
    pthread_create(&t, NULL, shortLived, &a); pthread_join(t, NULL); pthread_create(&t, NULL, shortLived, &b); pthread_join(t, NULL);
    assert(a && a == b && !a->id);
    for (int i = 0; i < 1000; i++) slow_say(slow_me(), "w_x_y", 0, i, 0);
    for (n = 0; pe2_slow_events(e, 64) == 64; n += 64) assert(near(e[0].took, (744 + n) * slow_tick));
    assert(n == 256);
    puts("threads ok");
    enum { TIMES = 20000000 };
    double at = CACurrentMediaTime(); static volatile int sink;
    for (int i = 0; i < TIMES; i++) sink = i;
    double plain = CACurrentMediaTime() - at; at = CACurrentMediaTime();
    for (int i = 0; i < TIMES; i++) SLOW_CALL("w_x_y", 0, sink = i);
    fprintf(stderr, "cost of a call: %.1f ns\n", (CACurrentMediaTime() - at - plain) / TIMES * 1e9);
}

static _Atomic int want;
static void *loader(void *unused) {
    pthread_setname_np("game loader");
    for (;;) { while (!want) usleep(200); int k = want; if (k == 1) pthread_mutex_lock(&section); else slim_lock(&slim, 1);
        want = 0; call("w_KERNEL32_VirtualAlloc", 90); if (k == 1) pthread_mutex_unlock(&section); else slim_unlock(&slim, 1); }
}
static void *presenter(void *unused) {
    pthread_setname_np("game main");
    for (int i = 0; i < 420; i++) {
        if (i == 200 || i == 300) {
            want = i / 100 - 1; while (want) {}
            if (i == 200) { SLOW_LOCK(&section, "a critical section", pthread_mutex_lock(&section)); pthread_mutex_unlock(&section); } else { slim_lock(&slim, 1); slim_unlock(&slim, 1); }
        } else if (i == 350) call("w_xinput1_4_XInputGetState", 70); else call("w_KERNEL32_Sleep", 16);
        double s[4]; slow_frame(s);
        daisy_frame_detail(&(daisy_frame_parts){.idle = s[0], .clock = s[1], .files = s[2], .running = s[3], .calls = 700, .passes = 30, .textures = 2});
        daisy_frame_shown();
    }
    exit(0);
}
int main(int argc, char **argv) {
    pthread_mutexattr_t a; pthread_mutexattr_init(&a); pthread_mutexattr_settype(&a, PTHREAD_MUTEX_RECURSIVE); pthread_mutex_init(&section, &a);
    if (argc > 1) { recorder(); return 0; }
    pthread_t t; pthread_create(&t, NULL, loader, NULL); pthread_create(&t, NULL, presenter, NULL);
    CFRunLoopRun();
}
