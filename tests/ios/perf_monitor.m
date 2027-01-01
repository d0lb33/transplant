// A program with a known cause for each slow frame, measured by the app's own monitor (test_perf.py checks the report).
#import <UIKit/UIKit.h>
#import "../../ios/PerfMonitor.h"
#include <assert.h>
#include <pthread.h>
#include <unistd.h>
#include <dlfcn.h>

static dispatch_semaphore_t go, done;
static double cost;
static volatile BOOL level;
static volatile double sink;
static __attribute__((noinline)) void updateWorld(double until) { while (CACurrentMediaTime() < until) for (int i=0; i<2000; i++) sink += i*.5; }
static __attribute__((noinline)) void loadLevel(double until) { while (CACurrentMediaTime() < until) for (int i=0; i<2000; i++) sink += i*.25; }
static void *mainThread(void *unused) {
    pthread_setname_np("game main");
    for (;;) {
        dispatch_semaphore_wait(go, DISPATCH_TIME_FOREVER);
        double now = CACurrentMediaTime();
        if (level) loadLevel(now+.120); else updateWorld(now+cost);
        dispatch_semaphore_signal(done);
    }
}
static void *presenter(void *unused) {
    pthread_setname_np("game 0x00401000");
    CAMetalLayer *layer = [CAMetalLayer layer];
    layer.device = MTLCreateSystemDefaultDevice();
    layer.drawableSize = CGSizeMake(320,180);
    daisy_metal_hud(0);
    assert(!dlopen("/usr/lib/libMTLHud.dylib", RTLD_NOLOAD | RTLD_LAZY));     // off, it costs nothing
    daisy_metal_hud(1);                      // turned on while the program runs, which has used Metal already
    assert(!layer.device || dlopen("/usr/lib/libMTLHud.dylib", RTLD_NOLOAD | RTLD_LAZY));     // Apple's HUD is there, not only asked for
    assert(!daisy_metal_hud_waits());
    id<CAMetalDrawable> drawable = layer.device ? daisy_next_drawable(layer) : nil;
    double next = CACurrentMediaTime();
    for (int i=0; next < CACurrentMediaTime()+1; i++) {
        BOOL slow = i >= 480;                        // eight seconds of a game that keeps 60 fps, then one thread is too slow
        if (i > 780) break;
        cost = slow ? .026 : .004;
        level = i == 300;
        dispatch_semaphore_signal(go);
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        double now = CACurrentMediaTime();
        daisy_gpu_ran(now-.006, now-.001);
        daisy_frame_detail(&(daisy_frame_parts){.idle = level ? .120 : cost, .running = .0002, .calls = 700});
        next = MAX(next+1/60., now);
        if (!slow) while ((now = CACurrentMediaTime()) < next) usleep((next-now)*1e6);
        daisy_frame_shown();
    }
    dispatch_sync(dispatch_get_main_queue(), ^{
        assert(!drawable || [layer.developerHUDProperties[@"mode"] isEqual:@"default"]);
    });
    daisy_metal_hud(0);
    dispatch_async(dispatch_get_main_queue(), ^{
        assert(!drawable || [layer.developerHUDProperties[@"mode"] isEqual:@"disabled"]);
        if (drawable) puts("The Metal HUD goes on and off");
        exit(0);
    });
    return NULL;
}
int main(void) {
    go = dispatch_semaphore_create(0);
    done = dispatch_semaphore_create(0);
    pthread_t a, b;
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_set_qos_class_np(&attr, QOS_CLASS_USER_INTERACTIVE, 0);
    pthread_create(&a, &attr, mainThread, NULL);
    pthread_create(&b, &attr, presenter, NULL);
    CFRunLoopRun();
}
