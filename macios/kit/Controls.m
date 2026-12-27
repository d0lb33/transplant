/* The app's touch controls, its library and its frame counter, for a Mac game (Controls.h). */
#import "Kit.h"
#import "Controls.h"
#import "Keys.h"
#import <GameController/GameController.h>
#import <objc/runtime.h>
#import <Metal/Metal.h>
#import <pthread.h>

static const TransplantApp *app;
void kit_hid_pad(TransplantPad p);                  // Hid.m

// ---- standing still ------------------------------------------------------------------------------------------------

/* Why the game waits. Its main thread waits where it asks for events and lets UIKit work meanwhile, any other thread where it
 * asks for the next picture: iOS allows no work of the graphics chip behind the app, and the library covers the game. */
enum { Away = 1, Library = 2, Over = 4 };
static int why, parked;                             // parked: the main thread stands still already
static pthread_mutex_t gate = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t moved = PTHREAD_COND_INITIALIZER;
static int waits(void) { pthread_mutex_lock(&gate); int w = why; pthread_mutex_unlock(&gate); return w; }
static void set(int bit, BOOL on) {
    pthread_mutex_lock(&gate);
    int was = why;
    why = on ? why | bit : why & ~bit;
    int now = why;
    pthread_cond_broadcast(&moved);
    pthread_mutex_unlock(&gate);
    if (!was == !now) return;
    kit_active(!now);
    if (now) kit_keep_prefs();
    kit_sound(!now);
}
BOOL kit_waits(void) { return waits() != 0; }
void kit_wait(void) {
    if (NSThread.isMainThread) {
        if (!waits()) return;
        pthread_mutex_lock(&gate); parked++; pthread_mutex_unlock(&gate);
        while (waits()) { kit_check_leave(); CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.1, true); }
        pthread_mutex_lock(&gate); parked--; pthread_mutex_unlock(&gate);
        return;
    }
    // Not before the main thread does: it may be waiting for this one's picture
    pthread_mutex_lock(&gate);
    while (why && parked) pthread_cond_wait(&moved, &gate);
    pthread_mutex_unlock(&gate);
}
/* A game can stand still inside its own frame, and the news that it goes on comes from the run loop in kit_wait. A Mac never
 * calls a game while it is in a call already, and some stop with an error then (winit). So news waits for the next look for events. */
static NSMutableArray<dispatch_block_t> *news;      // the main thread's
void kit_news(void) { while (!parked && news.count) { dispatch_block_t b = news[0]; [news removeObjectAtIndex:0]; b(); } }
void kit_tell(dispatch_block_t b) {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ kit_tell(b); }); return; }
    if (!news) news = [NSMutableArray new];
    if (parked || news.count) [news addObject:b]; else b();
}
void kit_rest(void) { pthread_mutex_lock(&gate); why |= Over; parked++; pthread_mutex_unlock(&gate); }
static void hold(int on) { set(Library, on != 0); }

// ---- frames --------------------------------------------------------------------------------------------------------

static __thread BOOL inside;                        // the app asks the layer itself
void kit_frames(void) {
    kit_swap(CAMetalLayer.class, @selector(nextDrawable), ^IMP(IMP old) { return imp_implementationWithBlock(^id(CAMetalLayer *me) {
        if (inside || !app) return ((id (*)(id, SEL))old)(me, @selector(nextDrawable));
        kit_wait();
        inside = YES;
        id d = app->drawable(me);
        inside = NO;
        return d;
    }); });
}
void kit_commands(id<MTLCommandBuffer> work) {
    if (app) [work addCompletedHandler:^(id<MTLCommandBuffer> done) { app->gpu(done.GPUStartTime, done.GPUEndTime); }];
}

// ---- the gamepad on the screen -------------------------------------------------------------------------------------

/* A controller of Apple's kind, which games ask for with the GameController framework. It is there from the first press on: a
 * game for a mouse would show the buttons of a controller otherwise. */
static GCController *shown;
static BOOL there, handled;
static void connect(void) {
    there = YES;
    [NSNotificationCenter.defaultCenter postNotificationName:GCControllerDidConnectNotification object:shown];
}
static void asked(void) { if (!handled && app) { handled = YES; app->wantsPad(); } }
void kit_want_pad(void) { asked(); }
BOOL kit_own_pad(id controller) { return controller && controller == shown; }
static BOOL yes(id me, SEL s, void *device) { return YES; }
void kit_pads(void) {
    class_addMethod(object_getClass(GCController.class), sel_registerName("supportsHIDDevice:"), (IMP)yes, "B@:^v");       // not on iOS: a game that knows both ways takes this one
    kit_swap(object_getClass(GCController.class), @selector(controllers), ^IMP(IMP old) { return imp_implementationWithBlock(^NSArray *(id me) {
        NSArray *all = ((NSArray *(*)(id, SEL))old)(me, @selector(controllers));
        if (!kit_from_game(__builtin_return_address(0))) return all;
        asked();
        kit_hid_other();
        return there && ![all containsObject:shown] ? [all arrayByAddingObject:shown] : all;
    }); });
}
static void pad(TransplantPad p) {
    kit_hid_pad(p);
    if (!shown) shown = [GCController controllerWithExtendedGamepad];
    GCExtendedGamepad *g = shown.extendedGamepad;
    struct { GCControllerButtonInput *b; float to; } all[] = {{g.buttonA, p.b >> 12 & 1}, {g.buttonB, p.b >> 13 & 1}, {g.buttonX, p.b >> 14 & 1}, {g.buttonY, p.b >> 15 & 1},
        {g.leftShoulder, p.b >> 8 & 1}, {g.rightShoulder, p.b >> 9 & 1}, {g.buttonMenu, p.b >> 4 & 1}, {g.buttonOptions, p.b >> 5 & 1},
        {g.leftThumbstickButton, p.b >> 6 & 1}, {g.rightThumbstickButton, p.b >> 7 & 1}, {g.leftTrigger, p.lt / 255.f}, {g.rightTrigger, p.rt / 255.f}};
    BOOL used = p.b || p.lt || p.rt || p.lx || p.ly || p.rx || p.ry;
    if (used && !there) connect();
    for (int i = 0; i < (int)(sizeof all / sizeof *all); i++) if (all[i].b.value != all[i].to) [all[i].b setValue:all[i].to];
    [g.dpad setValueForXAxis:(p.b >> 3 & 1) - (float)(p.b >> 2 & 1) yAxis:(p.b & 1) - (float)(p.b >> 1 & 1)];
    [g.leftThumbstick setValueForXAxis:MAX(-1, p.lx / 32767.f) yAxis:MAX(-1, p.ly / 32767.f)];
    [g.rightThumbstick setValueForXAxis:MAX(-1, p.rx / 32767.f) yAxis:MAX(-1, p.ry / 32767.f)];
}

// ---- keys ----------------------------------------------------------------------------------------------------------

static void key(int vk, int down, int ch) {
    if (vk == 1 || vk == 2 || vk == 4) { kit_button(vk == 4 ? 2 : vk - 1, down); return; }
    BOOL shift = NO;
    NSString *said = ch >= 32 && ch != 127 ? [NSString stringWithFormat:@"%C", (unichar)ch] : nil;
    int code = vk ? kit_key_windows(vk) : kit_key_of(said, &shift);
    if (code < 0) return;
    unichar plain = kit_letter((unsigned short)code, NO), now = kit_letter((unsigned short)code, kit_shift());
    kit_press((unsigned short)code, down != 0, kit_text((unsigned short)code, said ?: now ? said ?: [NSString stringWithCharacters:&now length:1] : @""),
              kit_text((unsigned short)code, plain ? [NSString stringWithCharacters:&plain length:1] : @""));
    if (!vk && down) kit_press((unsigned short)code, NO, said, said);       // a character that no key was named for comes once
}

// ---- the tables ----------------------------------------------------------------------------------------------------

static int locked(void) { return kit_captured; }
static const TransplantControls controls = {sizeof controls, hold, pad, key, kit_tap, kit_scroll, kit_move, kit_wheel, kit_where, locked, kit_presses};
__attribute__((visibility("default"))) const TransplantControls *transplant_mac_controls(const TransplantApp *a) {
    if (a && a->size >= sizeof *a) app = a;
    NSNotificationCenter *c = NSNotificationCenter.defaultCenter;
    [c addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(id n) { set(Away, YES); }];
    [c addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil usingBlock:^(id n) { set(Away, NO); }];
    return &controls;
}
