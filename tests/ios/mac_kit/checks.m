// A Mac game that asks for what games ask for and says what it got. mac_game.sh runs it twice: the second run finds what the first kept.
#import <Cocoa/Cocoa.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <GameController/GameController.h>
#import <IOKit/hid/IOHIDLib.h>
#import <dlfcn.h>
#import <MetalKit/MetalKit.h>
#include <AudioToolbox/AudioToolbox.h>
#include <mach-o/dyld.h>
#include <dirent.h>
#include <pthread.h>
#include <stdatomic.h>
#include <sys/mman.h>
static void say(const char *what, BOOL is) { fprintf(stderr, "check %s: %s\n", what, is ? "ok" : "FAILED"); }
static NSString *folder(void) { return [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"Checks"]; }
/* A game that looks for controllers through IOKit finds the gamepad on the screen, from its first press on. The table is the
 * one that the app has (macios/kit/Controls.h); its second entry after the size is the gamepad. */
typedef struct { uint16_t b; uint8_t lt, rt; int16_t lx, ly, rx, ry; } __attribute__((packed)) Pad;
typedef struct { uint32_t size; void (*hold)(int); void (*pad)(Pad); } Table;
static int found, gone, values; static long buttonA = -1, stickY; static IOHIDDeviceRef device;
static void came(void *c, IOReturn r, void *from, IOHIDDeviceRef d) { found++; device = d; }
static void went(void *c, IOReturn r, void *from, IOHIDDeviceRef d) { gone++; }
static void changed(void *c, IOReturn r, void *from, IOHIDValueRef v) {
    IOHIDElementRef e = IOHIDValueGetElement(v); uint32_t page = IOHIDElementGetUsagePage(e), usage = IOHIDElementGetUsage(e);
    values++;
    if (page == kHIDPage_Button && usage == 1) buttonA = IOHIDValueGetIntegerValue(v);
    if (page == kHIDPage_GenericDesktop && usage == kHIDUsage_GD_Y) stickY = IOHIDValueGetIntegerValue(v);
}
/* Some games listen on a thread of their own that runs its loop for nothing else (gilrs does) */
static _Atomic int heard; static _Atomic BOOL listens;
static void other(void *c, IOReturn r, void *from, IOHIDValueRef v) { heard++; }
static void *listener(void *x) {
    IOHIDManagerRef m = IOHIDManagerCreate(NULL, 0);
    IOHIDManagerSetDeviceMatching(m, (__bridge CFDictionaryRef)@{@"DeviceUsagePage": @1, @"DeviceUsage": @5});
    IOHIDManagerOpen(m, 0);
    IOHIDManagerRegisterInputValueCallback(m, other, NULL);
    IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    listens = YES;
    CFRunLoopRun();
    listens = NO;
    return NULL;
}
static void gamepad(void) {
    static pthread_t own; pthread_create(&own, NULL, listener, NULL); usleep(50000);
    const Table *(*table)(void *) = dlsym(RTLD_DEFAULT, "transplant_mac_controls"); const Table *t = table ? table(NULL) : NULL;
    static IOHIDManagerRef m; m = IOHIDManagerCreate(NULL, 0);
    IOHIDManagerSetDeviceMatchingMultiple(m, (__bridge CFArrayRef)@[@{@"DeviceUsagePage": @1, @"DeviceUsage": @4}, @{@"DeviceUsagePage": @1, @"DeviceUsage": @5}]);
    IOHIDManagerRegisterDeviceMatchingCallback(m, came, NULL); IOHIDManagerRegisterDeviceRemovalCallback(m, went, NULL); IOHIDManagerRegisterInputValueCallback(m, changed, NULL);
    IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetCurrent(), CFSTR("pads"));
    BOOL open = !IOHIDManagerOpen(m, 0);
    CFRunLoopRunInMode(CFSTR("pads"), .05, false);
    say("no IOKit controller before it is used", open && !found);
    if (t) t->pad((Pad){.b = 1 << 12, .ly = 32767});
    CFRunLoopRunInMode(CFSTR("pads"), .05, false);
    say("IOKit controller", found == 1 && device && [(__bridge id)IOHIDDeviceGetProperty(device, CFSTR("VendorID")) intValue] == 0x45e);
    IOHIDValueRef now = NULL; long y = 0;
    for (id e in CFBridgingRelease(device ? IOHIDDeviceCopyMatchingElements(device, NULL, 0) : NULL))
        if (IOHIDElementGetUsage((__bridge IOHIDElementRef)e) == kHIDUsage_GD_Y && !IOHIDDeviceGetValue(device, (__bridge IOHIDElementRef)e, &now)) y = IOHIDValueGetIntegerValue(now);
    say("IOKit values", buttonA == 1 && stickY == -32768 && y == -32768);
    if (t) t->pad((Pad){0});
    CFRunLoopRunInMode(CFSTR("pads"), .05, false);
    say("IOKit values let go", buttonA == 0 && stickY == 0 && values == 4);
    say("IOKit values on a thread of the game", listens && heard == 4);
}

@interface Game : NSObject <NSApplicationDelegate, MTKViewDelegate> @end
@interface CheckView : NSView @end
static int keys, frames, clicks, views, ticks; static long run; static CAMetalLayer *layer; static id<MTLCommandQueue> queue; static BOOL away;
static int inFrame, activated, tooEarly;
@implementation CheckView
- (BOOL)acceptsFirstResponder { return YES; }
- (void)keyDown:(NSEvent *)e { if (e.keyCode == 49 && [e.characters isEqual:@" "]) keys++; }
- (void)mouseDown:(NSEvent *)e { NSPoint p = [self convertPoint:e.locationInWindow fromView:nil]; if (fabs(p.x - 20) < 1 && fabs(p.y - 30) < 1) clicks++; }
@end
static void draw(void) {
    id<CAMetalDrawable> d = [layer nextDrawable];
    if (!d) return;
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = d.texture; p.colorAttachments[0].loadAction = MTLLoadActionClear; p.colorAttachments[0].storeAction = MTLStoreActionStore;
    p.colorAttachments[0].clearColor = MTLClearColorMake(0, .5, 1, 1);
    id<MTLCommandBuffer> b = [queue commandBuffer];
    [[b renderCommandEncoderWithDescriptor:p] endEncoding];
    [b presentDrawable:d]; [b commit]; frames++;
}
static void quiet(void *u, AudioQueueRef q, AudioQueueBufferRef b) { memset(b->mAudioData, 0, b->mAudioDataBytesCapacity); b->mAudioDataByteSize = b->mAudioDataBytesCapacity; AudioQueueEnqueueBuffer(q, b, 0, NULL); }
static int deep(int n) { volatile char room[1 << 16]; room[0] = room[sizeof room - 1] = (char)n; return n ? deep(n - 1) + room[0] : 0; }
static int tick(CVDisplayLinkRef l, const CVTimeStamp *a, const CVTimeStamp *b, CVOptionFlags c, CVOptionFlags *d, void *u) { static atomic_int in; if (atomic_fetch_add(&in, 1)) say("one call of the display link at a time", NO); ticks++; usleep(2000); atomic_fetch_sub(&in, 1); return 0; }
extern int helper(int), words(const char *);
static void last(void) { fprintf(stderr, "check end\n"); }
static void *leave(void *u) { exit(0); }
static void *worker(void *u) { @autoreleasepool { for (int i = 0; i < 30; i++) draw(); dispatch_sync(dispatch_get_main_queue(), ^{ away = YES; }); } return NULL; }
@implementation Game
- (void)mtkView:(MTKView *)v drawableSizeWillChange:(CGSize)s { }
- (void)drawInMTKView:(MTKView *)v {
    MTLRenderPassDescriptor *p = v.currentRenderPassDescriptor;
    if (!p || !p.depthAttachment.texture || !p.colorAttachments[0].resolveTexture) return;
    id<MTLCommandBuffer> b = [queue commandBuffer];
    [[b renderCommandEncoderWithDescriptor:p] endEncoding];
    [b presentDrawable:v.currentDrawable]; [b commit]; views++;
}
- (void)applicationDidFinishLaunching:(NSNotification *)n {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSInteger runs = [d integerForKey:@"runs"];
    CFPropertyListRef same = CFPreferencesCopyAppValue(CFSTR("runs"), kCFPreferencesCurrentApplication);
    say("preferences agree", runs == [(__bridge_transfer id)same integerValue]);
    say("preferences are only the game's", ![d objectForKey:@"DaisyFrameRate"] && ![d objectForKey:@"DaisyControlProfiles"]);
    [d setInteger:runs + 1 forKey:@"runs"];
    run = runs + 1;
    say("stack", deep(100) >= 0);
    say("tilde", [@"~/x".stringByExpandingTildeInPath isEqual:[NSHomeDirectory() stringByAppendingPathComponent:@"x"]]);
    NSString *save = [folder() stringByAppendingPathComponent:@"save.txt"];
    say("save of the last run", runs ? [[NSString stringWithContentsOfFile:save encoding:NSUTF8StringEncoding error:nil] intValue] == runs : ![NSFileManager.defaultManager fileExistsAtPath:save]);
    [NSFileManager.defaultManager createDirectoryAtPath:folder() withIntermediateDirectories:YES attributes:nil error:nil];
    [[NSString stringWithFormat:@"%ld", (long)runs + 1] writeToFile:save atomically:YES encoding:NSUTF8StringEncoding error:nil];
    // Some games save beside their program. This one is put there again before its second run (tests/ios/mac_game.sh)
    NSString *beside = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/userdata/save.txt"];
    say("save in its own folder", [NSString stringWithContentsOfFile:beside encoding:NSUTF8StringEncoding error:nil].integerValue == runs);
    [NSFileManager.defaultManager createDirectoryAtPath:beside.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    say("room in its own folder", [[NSString stringWithFormat:@"%ld", (long)runs + 1] writeToFile:beside atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    fprintf(stderr, "check run %ld\n", (long)runs + 1);
    say("home", [folder() hasPrefix:NSHomeDirectory()] && !strcmp(getenv("HOME"), NSHomeDirectory().fileSystemRepresentation));
    char exe[4096]; uint32_t size = sizeof exe;
    say("place of the program", !_NSGetExecutablePath(exe, &size) && strstr(exe, "Checks.app/Contents/MacOS/checks"));
    say("bundle", [NSBundle.mainBundle.bundleIdentifier hasPrefix:@"io.github.d0lb33.transplant.test.checks"] && [NSString stringWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"level" ofType:@"txt"] encoding:NSUTF8StringEncoding error:nil].length == 5);
    say("library of its own", helper(1) == 7);
    DIR *dir = opendir(NSBundle.mainBundle.resourceURL.fileSystemRepresentation); BOOL level = NO;      // Intel code has other names for these
    for (struct dirent *e; dir && (e = readdir(dir));) level |= !strcmp(e->d_name, "level.txt");
    say("files of a folder", level && !closedir(dir));
    int wrong = words(folder().fileSystemRepresentation);
    if (wrong) fprintf(stderr, "C++ part %d\n", wrong);
    say("C++", !wrong);
    void *plug = dlopen([NSBundle.mainBundle pathForResource:@"extra" ofType:@"so" inDirectory:@"PlugIns"].fileSystemRepresentation, RTLD_NOW);
    int (*in)(int) = plug ? dlsym(plug, "plugged") : NULL;
    say("plug-in of its own", in && in(2) == 8 && !dlsym(plug, "nothing") && !dlopen("@executable_path/none.dylib", RTLD_NOW));
    size_t page = 1 << 14;
    void *made = mmap(NULL, page, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANON, -1, 0), *plain = mmap(NULL, page, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    say("no memory for new code", made == MAP_FAILED && plain != MAP_FAILED && mprotect(plain, page, PROT_READ | PROT_EXEC));
    static const char *volatile text = "runtime code generation failed, restricted kernel?";      // what LuaJIT is known by
    say("LuaJIT goes on without code", *text && mmap(NULL, 65536, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0) == MAP_FAILED && mmap(NULL, 131072, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0) != MAP_FAILED);
    say("other memory", !mprotect(plain, page, PROT_READ) && !munmap(plain, page));
    gamepad();
    say("controllers", [GCController controllers] != nil);
    CFRunLoopRunInMode(CFSTR("pads"), .05, false);
    say("one kind of controller", gone == 1);

    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 640, 360) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    CheckView *v = [[CheckView alloc] initWithFrame:NSMakeRect(0, 0, 640, 360)];
    layer = [CAMetalLayer layer]; layer.device = MTLCreateSystemDefaultDevice(); layer.pixelFormat = MTLPixelFormatBGRA8Unorm; layer.drawableSize = CGSizeMake(640, 360);
    queue = [layer.device newCommandQueue];
    v.wantsLayer = YES; v.layer = layer; w.contentView = v;
    MTKView *m = [[MTKView alloc] initWithFrame:NSMakeRect(320, 0, 320, 180) device:layer.device];
    m.depthStencilPixelFormat = MTLPixelFormatDepth32Float; m.sampleCount = 4; m.delegate = self; m.clearColor = MTLClearColorMake(1, .5, 0, 1);
    [v addSubview:m];
    [w makeKeyAndOrderFront:nil]; [w makeFirstResponder:v];
    [w toggleFullScreen:nil];
    say("full screen takes a moment", w.frame.size.width == 640);
    static CVDisplayLinkRef l; CVDisplayLinkCreateWithActiveCGDisplays(&l); CVDisplayLinkSetOutputCallback(l, tick, NULL);
    for (int i = 0; i < 4; i++) { CVDisplayLinkStart(l); usleep(40000); CVDisplayLinkStop(l); }
    CVDisplayLinkStart(l);
    say("window", w.isKeyWindow && NSApp.keyWindow == w && NSScreen.mainScreen.frame.size.width >= 640);
    [NSApp postEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:w.windowNumber context:nil characters:@" " charactersIgnoringModifiers:@" " isARepeat:NO keyCode:49] atStart:NO];
    [NSApp postEvent:[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:NSMakePoint(20, 30) modifierFlags:0 timestamp:0 windowNumber:w.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1] atStart:NO];
    AudioStreamBasicDescription f = {48000, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, 8, 1, 8, 2, 32, 0};
    static AudioQueueRef q; OSStatus bad = AudioQueueNewOutput(&f, quiet, NULL, NULL, NULL, 0, &q);
    for (int i = 0; !bad && i < 3; i++) { AudioQueueBufferRef b; bad = AudioQueueAllocateBuffer(q, 8192, &b); if (!bad) quiet(NULL, q, b); }
    say("sound", !bad && !AudioQueueStart(q, NULL));
    static pthread_t t; pthread_create(&t, NULL, worker, NULL);
    [NSTimer scheduledTimerWithTimeInterval:3 repeats:NO block:^(NSTimer *x) {
        say("key", keys == 1); say("click", clicks == 1); say("frames of another thread", frames == 30 && away);
        say("full screen", CGSizeEqualToSize(w.frame.size, NSScreen.mainScreen.frame.size) && CGSizeEqualToSize(v.frame.size, w.frame.size) && w.styleMask & NSWindowStyleMaskFullScreen);
        say("MTKView", views > 20); say("display link", ticks > 20);
        __block BOOL drew = NO;
        NSImage *i = [NSImage imageWithSize:NSMakeSize(4, 4) flipped:NO drawingHandler:^BOOL(NSRect r) { drew = NSGraphicsContext.currentContext && r.size.width == 4; return YES; }];
        say("drawn image", i && !drew && [i CGImageForProposedRect:NULL context:nil hints:nil] && drew);
        [self pause];
        [NSTimer scheduledTimerWithTimeInterval:.3 repeats:NO block:^(NSTimer *y) {
        say("news after the frame", activated == 1);
        if (run == 1) [NSApp terminate:nil];
        else { pthread_t x; pthread_create(&x, NULL, leave, NULL); }       // some games end from another thread
        }];
    }];
}
/* The library opens over the game and closes while the game waits for its next picture. It hears that it goes on after the frame */
- (void)pause {
    const Table *t = ((const Table *(*)(void *))dlsym(RTLD_DEFAULT, "transplant_mac_controls"))(NULL);
    activated = 0;
    t->hold(1);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ t->hold(0); });
    inFrame = 1; @autoreleasepool { [layer nextDrawable]; } inFrame = 0;
    say("no news inside a frame", !tooEarly && !activated);
}
- (void)applicationDidBecomeActive:(NSNotification *)n { activated++; tooEarly += inFrame; }
- (void)applicationWillTerminate:(NSNotification *)n { say("told of its end", run == 1); }
@end
int main(int argc, const char **argv) { @autoreleasepool {
    atexit(last);
    static Game *g; g = [Game new];
    [NSApplication sharedApplication].delegate = g;
    [NSApp run];
} return 9; }
