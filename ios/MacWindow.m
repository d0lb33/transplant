#import "MacWindow.h"
#if TARGET_OS_MACCATALYST
#import <objc/message.h>
#include <pthread.h>
#include <stdatomic.h>
#include <time.h>
static NSString *const askedKey = @"DaisyGameFullScreen", *const fullKey = @"DaisyMacFullScreen", *const shapedKey = @"DaisyMacWindowShaped";
static _Atomic uint64_t whole;                   // points, width << 32 | height
static __weak UIWindowScene *ours;
static int wanted = -1;                          // full screen or a window, until it is so
static BOOL turning, closing; static double turned;
static BOOL ready;                               // the game has shown pictures for half a second
static double seconds(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }
static id app(void) { return [NSClassFromString(@"NSApplication") valueForKey:@"sharedApplication"]; }
enum { RESIZABLE = 1 << 3, FULL = 1 << 14 };     // NSWindowStyleMask
static BOOL isFull(id window) { return ([[window valueForKey:@"styleMask"] unsignedLongValue] & FULL) != 0; }
static id gameWindow(void) {
    for (id w in [app() valueForKey:@"windows"])
        if ([[w valueForKey:@"isVisible"] boolValue] && [[w valueForKey:@"styleMask"] unsignedLongValue] & RESIZABLE && ![w isKindOfClass:NSClassFromString(@"NSPanel")]) return w;
    return nil;
}
static void measure(void) {
    id screen = [gameWindow() valueForKey:@"screen"] ?: [NSClassFromString(@"NSScreen") valueForKey:@"mainScreen"]; if (!screen) return;
    CGSize s = [[screen valueForKey:@"frame"] CGRectValue].size; UIEdgeInsets in = {0};
    NSValue *v = [screen valueForKey:@"safeAreaInsets"]; [v getValue:&in size:sizeof in];      // NSEdgeInsets is the same four numbers
    double h = s.height - (in.top > 0 ? in.top + 1 : 0);                                         // macOS leaves the line under the menu bar out too
    if (s.width >= 1 && h >= 1) whole = (uint64_t)(uint32_t)lround(s.width) << 32 | (uint32_t)lround(h);
}
int daisy_mac_whole(double *w, double *h) { uint64_t v = whole; if (!v) return 0; *w = v >> 32; *h = (uint32_t)v; return 1; }

static void follow(void) {
    if (wanted < 0 || closing || !ready) return;
    id w = gameWindow(); if (!w || (turning && seconds() - turned < 5)) return;                 // the end of a change comes back here
    if (isFull(w) == (wanted != 0)) { wanted = -1; return; }
    if (![[app() valueForKey:@"isActive"] boolValue]) return;                                   // nobody is taken away from another app: when this one is in front again
    fprintf(stderr, "mac window: %s next\n", wanted ? "full screen" : "a window");
    wanted = -1; ((void (*)(id, SEL, id))objc_msgSend)(w, NSSelectorFromString(@"toggleFullScreen:"), nil);
}
// Catalyst ends an app whose full screen began while it was still launching ("Unbalanced state change freezing/thawing"), and says nowhere when that is over.
// So nothing changes before the game has pictures. macOS brings the window's place back by itself, but its full screen only after some ways to quit: that is done here.
static void started(void) {
    id w = gameWindow(); ready = YES;
    if (wanted < 0 && w && !isFull(w) && [NSUserDefaults.standardUserDefaults boolForKey:fullKey]) wanted = 1;
    follow();
}
void daisy_mac_asks(int full) {
    static DaisyAsks a; static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER; static int half;
    double t = seconds(); pthread_mutex_lock(&mu); int news = daisy_asks(&a, full, t), first = !half && t - a.first >= .5; half |= first; pthread_mutex_unlock(&mu);
    if (first) dispatch_async(dispatch_get_main_queue(), ^{ started(); });
    if (news) dispatch_async(dispatch_get_main_queue(), ^{
        NSUserDefaults *d = NSUserDefaults.standardUserDefaults; NSNumber *before = [d objectForKey:askedKey];
        [d setBool:full != 0 forKey:askedKey];
        if (daisy_asks_follow(before ? before.boolValue : -1, full != 0)) { wanted = full != 0; follow(); }
    });
}
// The first window of a game has the shape of the screen, so that its picture fills it. After that its size is the person's.
static void shape(void) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults; UIWindowScene *s = ours; id w = gameWindow(); double sw, sh;
    if ([d boolForKey:shapedKey] || !s || !w || isFull(w) || turning || !daisy_mac_whole(&sw, &sh)) return;
    CGRect f = s.effectiveGeometry.systemFrame; double bar = s.windows.firstObject.safeAreaInsets.top, wide = daisy_asks_wide(f.size.height, bar, sw, sh);
    if (CGRectIsEmpty(f) || bar <= 0 || wide <= 0) return;
    [d setBool:YES forKey:shapedKey];
    f.origin.x += (f.size.width - wide) / 2; f.size.width = wide;
    [s requestGeometryUpdateWithPreferences:[[UIWindowSceneGeometryPreferencesMac alloc] initWithSystemFrame:f] errorHandler:^(NSError *e) { fprintf(stderr, "mac window: %s\n", e.localizedDescription.UTF8String); }];
}
static void turns(BOOL on) { turning = on; turned = seconds(); }
void daisy_mac_window(UIWindowScene *scene) {
    ours = scene; measure();
    static int once; if (once++) return;
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    void (^on)(NSString *, void (^)(void)) = ^(NSString *name, void (^what)(void)) { [nc addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *n) { (void)n; what(); }]; };
    on(@"NSApplicationWillTerminateNotification", ^{ closing = YES; });
    on(@"NSWindowWillEnterFullScreenNotification", ^{ turns(YES); });
    on(@"NSWindowWillExitFullScreenNotification", ^{ turns(YES); });
    void (^done)(void) = ^{
        turns(NO); measure(); id w = gameWindow(); if (closing || !w) return;
        fprintf(stderr, "mac window: %s\n", isFull(w) ? "full screen" : "in a window");
        [NSUserDefaults.standardUserDefaults setBool:isFull(w) forKey:fullKey];
        dispatch_async(dispatch_get_main_queue(), ^{ follow(); shape(); });
    };
    on(@"NSWindowDidEnterFullScreenNotification", done);
    on(@"NSWindowDidExitFullScreenNotification", done);
    on(@"NSWindowDidChangeScreenNotification", ^{ measure(); });
    on(@"NSApplicationDidChangeScreenParametersNotification", ^{ measure(); });
    void (^front)(void) = ^{ dispatch_async(dispatch_get_main_queue(), ^{ measure(); follow(); shape(); }); };
    on(@"NSApplicationDidBecomeActiveNotification", front);
    on(@"NSWindowDidBecomeKeyNotification", front);
}
#endif
