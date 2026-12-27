/* Controllers for games that look for them through IOKit, as gilrs, GLFW and many engines do. iOS has these functions but lists
 * no device. Here there is one, an Xbox 360 controller, whose layout the games' own tables know: the gamepad on the screen, or
 * one that is connected. SDL and others ask GameController first, and leave this one alone (supportsHIDDevice:). */
#import "Kit.h"
#import "Controls.h"
#import <GameController/GameController.h>
#import <mach/mach_time.h>
#import <objc/runtime.h>
#import <os/lock.h>

typedef void (*Seen)(void *context, int result, void *sender, void *device);        /* also for values, with the value last */
enum { Desktop = 1, Buttons = 9, Joystick = 4, GamePad = 5, MultiAxis = 8, Service = 0x7ead0001, Unsupported = (int)0xE00002C7 };
static const uint64_t entry = 0x100007ead;

@interface KitHidElement : NSObject { @public uint32_t type, page, usage, cookie; long min, max; NSArray *children; } @end
@implementation KitHidElement @end
@interface KitHidValue : NSObject { @public KitHidElement *of; long is; uint64_t at; uint8_t bytes[8]; } @end
@implementation KitHidValue @end
/* Who wants to hear of values: a manager, the device or a queue, each on run loops or a queue of its own. */
@interface KitHidListener : NSObject { @public Seen matched, removed, valued; void *matchedFor, *removedFor, *valuedFor; NSMutableArray *loops; dispatch_queue_t on; BOOL open, wants, told; void (^cancelled)(void); NSMutableDictionary *more; }
- (void)run:(void (^)(void))work;
@end
@interface KitHidDevice : KitHidListener { @public NSArray<KitHidElement *> *all; KitHidElement *top; NSDictionary *about; } @end
@interface KitHidManager : KitHidListener @end
@interface KitHidQueue : KitHidListener { @public NSMutableSet *of; NSMutableArray *values; long depth; void (*ready)(void *, int, void *); } @end

static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
static NSHashTable<KitHidListener *> *listeners;
static KitHidDevice *device;
static long now[21];                                /* by cookie - 1: 15 buttons, 6 axes */
static BOOL there, asked, other;                    /* other: the game has Apple's controllers */

@implementation KitHidListener
- (instancetype)init { if ((self = [super init])) { loops = [NSMutableArray new]; more = [NSMutableDictionary new]; os_unfair_lock_lock(&lock); if (!listeners) listeners = [NSHashTable weakObjectsHashTable]; [listeners addObject:self]; os_unfair_lock_unlock(&lock); } return self; }
- (void)run:(void (^)(void))work {
    if (on) { dispatch_async(on, work); return; }
    NSArray *to;
    @synchronized (self) { to = loops.firstObject; }
    if (!to) return;
    CFRunLoopRef loop = (__bridge CFRunLoopRef)to[0];
    CFRunLoopPerformBlock(loop, (__bridge CFStringRef)to[1], work);
    CFRunLoopWakeUp(loop);
}
- (BOOL)placed { @synchronized (self) { return on || loops.count; } }
@end
@implementation KitHidManager @end
@implementation KitHidQueue @end
@implementation KitHidDevice
- (instancetype)init {
    if (!(self = [super init])) return nil;
    NSMutableArray *list = [NSMutableArray new];
    KitHidElement *(^add)(uint32_t, uint32_t, uint32_t, long, long) = ^(uint32_t type, uint32_t page, uint32_t usage, long min, long max) {
        KitHidElement *e = [KitHidElement new];
        e->type = type; e->page = page; e->usage = usage; e->min = min; e->max = max; e->cookie = (uint32_t)list.count + 1;
        [list addObject:e];
        return e;
    };
    for (uint32_t i = 1; i <= 15; i++) add(2, Buttons, i, 0, 1);
    for (uint32_t i = 0; i < 6; i++) add(1, Desktop, 0x30 + i, i == 2 || i == 5 ? 0 : -32768, i == 2 || i == 5 ? 255 : 32767);     // X Y Z Rx Ry Rz
    top = [KitHidElement new];
    top->type = 513; top->page = Desktop; top->usage = GamePad; top->cookie = 22; top->children = list.copy;
    all = [list arrayByAddingObject:top];
    about = @{@"VendorID": @0x45e, @"ProductID": @0x28e, @"VersionNumber": @0, @"Product": @"Xbox 360 Controller", @"Manufacturer": @"Microsoft", @"Transport": @"USB", @"LocationID": @0x14100000,
              @"PrimaryUsagePage": @(Desktop), @"PrimaryUsage": @(GamePad), @"DeviceUsagePage": @(Desktop), @"DeviceUsage": @(GamePad), @"DeviceUsagePairs": @[@{@"DeviceUsagePage": @(Desktop), @"DeviceUsage": @(GamePad)}],
              @"SerialNumber": @"Transplant", @"MaxInputReportSize": @20, @"MaxOutputReportSize": @8, @"MaxFeatureReportSize": @0, @"ReportInterval": @8000, @"CountryCode": @0, @"Elements": @[]};
    return self;
}
@end
static KitHidDevice *pad(void) { static dispatch_once_t once; dispatch_once(&once, ^{ device = [KitHidDevice new]; }); return device; }
static KitHidValue *value(KitHidElement *e, long is) {
    KitHidValue *v = [KitHidValue new];
    v->of = e; v->is = is; v->at = mach_absolute_time();
    memcpy(v->bytes, &is, sizeof v->bytes);
    return v;
}
static NSArray<KitHidListener *> *everyone(void) { os_unfair_lock_lock(&lock); NSArray *a = listeners.allObjects; os_unfair_lock_unlock(&lock); return a ?: @[]; }

/* Tells a manager of the device once it is open, has a place to be called and there is one, in whichever order that comes. */
static void tell(KitHidListener *m) {
    if (![m isKindOfClass:KitHidManager.class]) return;
    @synchronized (m) { if (!there || other || !m->open || !m->wants || m->told || !m->matched || ![m placed]) return; m->told = YES; }
    [m run:^{ if (m->matched) m->matched(m->matchedFor, 0, (__bridge void *)m, (__bridge void *)pad()); }];
}
static void appear(void) { if (there) return; there = YES; for (KitHidListener *m in everyone()) tell(m); }

static void state(const long *to) {
    for (int i = 0; i < 21; i++) {
        os_unfair_lock_lock(&lock);
        BOOL same = now[i] == to[i];
        now[i] = to[i];
        os_unfair_lock_unlock(&lock);
        if (same || !there || other) continue;
        KitHidValue *v = value(pad()->all[i], to[i]);
        for (KitHidListener *l in everyone()) {
            if ([l isKindOfClass:KitHidQueue.class]) {
                KitHidQueue *q = (KitHidQueue *)l;
                @synchronized (q) { if (!q->open || ![q->of containsObject:v->of]) continue; if ((long)q->values.count >= MAX(q->depth, 1)) [q->values removeObjectAtIndex:0]; [q->values addObject:v]; }
                if (q->ready) [q run:^{ if (q->ready) q->ready(q->valuedFor, 0, (__bridge void *)q); }];
            } else if (l->valued && l->open && (l == device || l->wants))
                [l run:^{ if (l->valued) l->valued(l->valuedFor, 0, (__bridge void *)device, (__bridge void *)v); }];
        }
    }
}
/* What is on the screen and what is connected are one controller. HID counts down as more, unlike XInput. */
static TransplantPad drawn, held;
static void both(void) {
    TransplantPad p = drawn;
    p.b |= held.b; p.lt = MAX(p.lt, held.lt); p.rt = MAX(p.rt, held.rt);
    if (!p.lx && !p.ly) { p.lx = held.lx; p.ly = held.ly; }
    if (!p.rx && !p.ry) { p.rx = held.rx; p.ry = held.ry; }
    static const int bit[] = {12, 13, 14, 15, 8, 9, 6, 7, 4, 5, 10, 0, 1, 2, 3};   // A B X Y, shoulders, sticks, start, back, guide, up down left right
    long to[21];
    for (int i = 0; i < 15; i++) to[i] = p.b >> bit[i] & 1;
    long axes[] = {p.lx, -1 - p.ly, p.lt, p.rx, -1 - p.ry, p.rt};
    if (!p.ly) axes[1] = 0;
    if (!p.ry) axes[4] = 0;
    memcpy(to + 15, axes, sizeof axes);
    state(to);
}
void kit_hid_pad(TransplantPad p) {
    drawn = p;
    if (!asked || other) return;
    if (p.b || p.lt || p.rt || p.lx || p.ly || p.rx || p.ry) appear();              // as in Controls.m: only once it is used
    both();
}
void kit_hid_other(void) {
    if (other) return;
    other = YES;
    for (KitHidListener *m in everyone()) if (m->told && m->removed) [m run:^{ if (m->removed) m->removed(m->removedFor, 0, (__bridge void *)m, (__bridge void *)pad()); }];
}

static void follow(GCController *c) {
    GCExtendedGamepad *g = c.extendedGamepad;
    if (!g || other) return;
    appear();
    g.valueChangedHandler = ^(GCExtendedGamepad *p, GCControllerElement *e) {
        struct { GCControllerButtonInput *b; int bit; } all[] = {{p.buttonA, 12}, {p.buttonB, 13}, {p.buttonX, 14}, {p.buttonY, 15}, {p.leftShoulder, 8}, {p.rightShoulder, 9}, {p.buttonMenu, 4}, {p.buttonOptions, 5},
            {p.leftThumbstickButton, 6}, {p.rightThumbstickButton, 7}, {p.buttonHome, 10}, {p.dpad.up, 0}, {p.dpad.down, 1}, {p.dpad.left, 2}, {p.dpad.right, 3}};
        TransplantPad to = {0};
        for (int i = 0; i < (int)(sizeof all / sizeof *all); i++) if (all[i].b.pressed) to.b |= 1u << all[i].bit;
        to.lt = (uint8_t)lroundf(p.leftTrigger.value * 255); to.rt = (uint8_t)lroundf(p.rightTrigger.value * 255);
        to.lx = (int16_t)lroundf(p.leftThumbstick.xAxis.value * 32767); to.ly = (int16_t)lroundf(p.leftThumbstick.yAxis.value * 32767);
        to.rx = (int16_t)lroundf(p.rightThumbstick.xAxis.value * 32767); to.ry = (int16_t)lroundf(p.rightThumbstick.yAxis.value * 32767);
        if (kit_waits()) to = (TransplantPad){0};
        held = to;
        both();
    };
}
static void search(void) {
    if (asked) return;
    asked = YES;
    kit_want_pad();
    dispatch_async(dispatch_get_main_queue(), ^{
        for (GCController *c in GCController.controllers) follow(c);
        [NSNotificationCenter.defaultCenter addObserverForName:GCControllerDidConnectNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { if (!kit_own_pad(n.object)) follow(n.object); }];
        [NSNotificationCenter.defaultCenter addObserverForName:GCControllerDidDisconnectNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { held = (TransplantPad){0}; both(); }];
    });
}

/* A game that names kinds of devices, one of which is a controller. One that lists all there are (hidapi) wants to talk to them
 * in their own language, and is told of none. */
static BOOL fits(NSDictionary *d) {
    if (![d isKindOfClass:NSDictionary.class] || !d.count) return NO;
    NSNumber *page = d[@"DeviceUsagePage"] ?: d[@"PrimaryUsagePage"], *usage = d[@"DeviceUsage"] ?: d[@"PrimaryUsage"], *maker = d[@"VendorID"], *model = d[@"ProductID"];
    if (page.intValue != Desktop || (maker && maker.intValue != 0x45e) || (model && model.intValue != 0x28e)) return NO;
    return !usage || usage.intValue == Joystick || usage.intValue == GamePad || usage.intValue == MultiAxis;
}

// ---- the functions -------------------------------------------------------------------------------------------------

#define ME(x) ((__bridge KitHidListener *)(x))
#define ELEMENT(x) ((__bridge KitHidElement *)(x))
static unsigned long kind(id x) { return CFGetTypeID((__bridge CFTypeRef)x); }
/* A game's own thread runs its loop for this alone. Without a source in it the loop would end at once, and the thread with it. */
static void nothing(void *info) { }
static void place(void *l, CFRunLoopRef r, CFStringRef mode) {
    if (!l || !r || !mode) return;
    CFRunLoopSourceContext c = {.perform = nothing};
    id source = CFBridgingRelease(CFRunLoopSourceCreate(NULL, 0, &c));
    CFRunLoopAddSource(r, (__bridge CFRunLoopSourceRef)source, mode);
    @synchronized (ME(l)) { [ME(l)->loops addObject:@[(__bridge id)r, (__bridge id)mode, source]]; }
    tell(ME(l));
}
static void unplace(void *l, CFRunLoopRef r, CFStringRef mode) {
    if (!l || !r || !mode) return;
    @synchronized (ME(l)) {
        for (NSArray *a in ME(l)->loops.copy) if (a[0] == (__bridge id)r && [a[1] isEqual:(__bridge id)mode]) {
            CFRunLoopRemoveSource(r, (__bridge CFRunLoopSourceRef)a[2], mode);
            [ME(l)->loops removeObjectIdenticalTo:a];
        }
    }
}
static void cancel(void *l) { KitHidListener *m = ME(l); m->open = NO; void (^c)(void) = m->cancelled; m->cancelled = nil; if (c) dispatch_async(m->on ?: dispatch_get_main_queue(), c); }

void *IOHIDManagerCreate(CFAllocatorRef a, uint32_t options) { return (__bridge_retained void *)[KitHidManager new]; }
unsigned long IOHIDManagerGetTypeID(void) { static unsigned long t; if (!t) t = kind([KitHidManager new]); return t; }
int IOHIDManagerOpen(void *m, uint32_t options) { ME(m)->open = YES; tell(ME(m)); return 0; }
int IOHIDManagerClose(void *m, uint32_t options) { ME(m)->open = ME(m)->told = NO; return 0; }
CFTypeRef IOHIDManagerGetProperty(void *m, CFStringRef key) { return (__bridge CFTypeRef)ME(m)->more[(__bridge id)key]; }
Boolean IOHIDManagerSetProperty(void *m, CFStringRef key, CFTypeRef to) { ME(m)->more[(__bridge id)key] = (__bridge id)to; return true; }
static void wants(void *m, BOOL yes) { ME(m)->wants = yes; if (yes) search(); tell(ME(m)); }
void IOHIDManagerSetDeviceMatching(void *m, CFDictionaryRef d) { wants(m, fits((__bridge NSDictionary *)d)); }
void IOHIDManagerSetDeviceMatchingMultiple(void *m, CFArrayRef all) { BOOL yes = NO; for (NSDictionary *d in (__bridge NSArray *)all) yes |= fits(d); wants(m, yes); }
CFSetRef IOHIDManagerCopyDevices(void *m) { return ME(m)->wants && there && !other ? (__bridge_retained CFSetRef)[NSSet setWithObject:pad()] : NULL; }
void IOHIDManagerRegisterDeviceMatchingCallback(void *m, Seen f, void *c) { ME(m)->matchedFor = c; ME(m)->matched = f; tell(ME(m)); }
void IOHIDManagerRegisterDeviceRemovalCallback(void *m, Seen f, void *c) { ME(m)->removedFor = c; ME(m)->removed = f; }
void IOHIDManagerRegisterInputValueCallback(void *m, Seen f, void *c) { ME(m)->valuedFor = c; ME(m)->valued = f; }
void IOHIDManagerRegisterInputReportCallback(void *m, void *f, void *c) { }
void IOHIDManagerRegisterInputReportWithTimeStampCallback(void *m, void *f, void *c) { }
void IOHIDManagerSetInputValueMatching(void *m, CFDictionaryRef d) { }
void IOHIDManagerSetInputValueMatchingMultiple(void *m, CFArrayRef d) { }
void IOHIDManagerScheduleWithRunLoop(void *m, CFRunLoopRef r, CFStringRef mode) { place(m, r, mode); }
void IOHIDManagerUnscheduleFromRunLoop(void *m, CFRunLoopRef r, CFStringRef mode) { unplace(m, r, mode); }
void IOHIDManagerSetDispatchQueue(void *m, dispatch_queue_t q) { ME(m)->on = q; }
void IOHIDManagerSetCancelHandler(void *m, dispatch_block_t f) { ME(m)->cancelled = f; }
void IOHIDManagerActivate(void *m) { ME(m)->open = YES; tell(ME(m)); }
void IOHIDManagerCancel(void *m) { cancel(m); }
void IOHIDManagerSaveToPropertyDomain(void *m, CFStringRef a, CFStringRef b, CFStringRef c, uint32_t options) { }

void *IOHIDDeviceCreate(CFAllocatorRef a, uint32_t service) { return service == Service ? (__bridge_retained void *)pad() : NULL; }
unsigned long IOHIDDeviceGetTypeID(void) { return kind(pad()); }
int IOHIDDeviceOpen(void *d, uint32_t options) { ME(d)->open = YES; return 0; }
int IOHIDDeviceClose(void *d, uint32_t options) { return 0; }
uint32_t IOHIDDeviceGetService(void *d) { return d ? Service : 0; }
Boolean IOHIDDeviceConformsTo(void *d, uint32_t page, uint32_t usage) { return page == Desktop && usage == GamePad; }
CFTypeRef IOHIDDeviceGetProperty(void *d, CFStringRef key) { return !d || !key ? NULL : (__bridge CFTypeRef)(pad()->about[(__bridge id)key] ?: ME(d)->more[(__bridge id)key]); }
Boolean IOHIDDeviceSetProperty(void *d, CFStringRef key, CFTypeRef to) { ME(d)->more[(__bridge id)key] = (__bridge id)to; return true; }
CFArrayRef IOHIDDeviceCopyMatchingElements(void *d, CFDictionaryRef match, uint32_t options) {
    NSDictionary *m = (__bridge NSDictionary *)match;
    NSMutableArray *a = [NSMutableArray new];
    for (KitHidElement *e in pad()->all) {
        NSNumber *page = m[@"UsagePage"], *usage = m[@"Usage"], *type = m[@"Type"], *cookie = m[@"ElementCookie"];
        if ((!page || page.unsignedIntValue == e->page) && (!usage || usage.unsignedIntValue == e->usage) && (!type || type.unsignedIntValue == e->type) && (!cookie || cookie.unsignedIntValue == e->cookie)) [a addObject:e];
    }
    return (__bridge_retained CFArrayRef)a;
}
int IOHIDDeviceGetValue(void *d, void *element, void **to) {
    KitHidElement *e = ELEMENT(element);
    if (!e || !e->cookie || e->cookie > 21) return Unsupported;
    static NSMutableArray *last; static dispatch_once_t once;                       // the caller does not own it: the element's latest one stays
    dispatch_once(&once, ^{ last = [NSMutableArray new]; for (int i = 0; i < 21; i++) [last addObject:NSNull.null]; });
    os_unfair_lock_lock(&lock); long is = now[e->cookie - 1]; os_unfair_lock_unlock(&lock);
    KitHidValue *v = value(e, is);
    @synchronized (last) { CFAutorelease((__bridge_retained CFTypeRef)last[e->cookie - 1]); last[e->cookie - 1] = v; }
    if (to) *to = (__bridge void *)v;
    return 0;
}
void IOHIDDeviceRegisterRemovalCallback(void *d, void *f, void *c) { }
void IOHIDDeviceRegisterInputValueCallback(void *d, Seen f, void *c) { ME(d)->valuedFor = c; ME(d)->valued = f; }
void IOHIDDeviceSetInputValueMatching(void *d, CFDictionaryRef m) { }
void IOHIDDeviceSetInputValueMatchingMultiple(void *d, CFArrayRef m) { }
void IOHIDDeviceRegisterInputReportCallback(void *d, uint8_t *to, CFIndex size, void *f, void *c) { }
void IOHIDDeviceRegisterInputReportWithTimeStampCallback(void *d, uint8_t *to, CFIndex size, void *f, void *c) { }
int IOHIDDeviceGetReport(void *d, uint32_t type, CFIndex which, uint8_t *to, CFIndex *size) { return Unsupported; }
int IOHIDDeviceSetReport(void *d, uint32_t type, CFIndex which, const uint8_t *from, CFIndex size) { return Unsupported; }
int IOHIDDeviceSetValue(void *d, void *e, void *v) { return Unsupported; }
void IOHIDDeviceScheduleWithRunLoop(void *d, CFRunLoopRef r, CFStringRef mode) { place(d, r, mode); }
void IOHIDDeviceUnscheduleFromRunLoop(void *d, CFRunLoopRef r, CFStringRef mode) { unplace(d, r, mode); }
void IOHIDDeviceSetDispatchQueue(void *d, dispatch_queue_t q) { ME(d)->on = q; }
void IOHIDDeviceSetCancelHandler(void *d, dispatch_block_t f) { ME(d)->cancelled = f; }
void IOHIDDeviceActivate(void *d) { ME(d)->open = YES; }
void IOHIDDeviceCancel(void *d) { cancel(d); }

unsigned long IOHIDElementGetTypeID(void) { return kind(pad()->top); }
uint32_t IOHIDElementGetType(void *e) { return ELEMENT(e)->type; }
uint32_t IOHIDElementGetCollectionType(void *e) { return e && ELEMENT(e)->children ? 1 : 0; }
uint32_t IOHIDElementGetUsagePage(void *e) { return ELEMENT(e)->page; }
uint32_t IOHIDElementGetUsage(void *e) { return ELEMENT(e)->usage; }
uint32_t IOHIDElementGetCookie(void *e) { return ELEMENT(e)->cookie; }
CFIndex IOHIDElementGetLogicalMin(void *e) { return ELEMENT(e)->min; }
CFIndex IOHIDElementGetLogicalMax(void *e) { return ELEMENT(e)->max; }
CFIndex IOHIDElementGetPhysicalMin(void *e) { return ELEMENT(e)->min; }
CFIndex IOHIDElementGetPhysicalMax(void *e) { return ELEMENT(e)->max; }
CFArrayRef IOHIDElementGetChildren(void *e) { return (__bridge CFArrayRef)ELEMENT(e)->children; }
void *IOHIDElementGetParent(void *e) { return ELEMENT(e) == pad()->top ? NULL : (__bridge void *)pad()->top; }
void *IOHIDElementGetDevice(void *e) { return (__bridge void *)pad(); }
CFStringRef IOHIDElementGetName(void *e) { return NULL; }
CFTypeRef IOHIDElementGetProperty(void *e, CFStringRef key) { return NULL; }
uint32_t IOHIDElementGetReportID(void *e) { return 0; }
uint32_t IOHIDElementGetReportSize(void *e) { return ELEMENT(e)->max > 255 ? 16 : ELEMENT(e)->max > 1 ? 8 : 1; }
uint32_t IOHIDElementGetReportCount(void *e) { return 1; }
uint32_t IOHIDElementGetUnit(void *e) { return 0; }
uint32_t IOHIDElementGetUnitExponent(void *e) { return 0; }
Boolean IOHIDElementIsRelative(void *e) { return false; }
Boolean IOHIDElementIsArray(void *e) { return false; }
Boolean IOHIDElementIsVirtual(void *e) { return false; }
Boolean IOHIDElementIsWrapping(void *e) { return false; }
Boolean IOHIDElementIsNonLinear(void *e) { return false; }
Boolean IOHIDElementHasNullState(void *e) { return false; }
Boolean IOHIDElementHasPreferredState(void *e) { return true; }

#define VALUE(x) ((__bridge KitHidValue *)(x))
unsigned long IOHIDValueGetTypeID(void) { return kind([KitHidValue new]); }
void *IOHIDValueCreateWithIntegerValue(CFAllocatorRef a, void *e, uint64_t at, CFIndex is) { KitHidValue *v = value(ELEMENT(e), is); v->at = at; return (__bridge_retained void *)v; }
void *IOHIDValueGetElement(void *v) { return (__bridge void *)VALUE(v)->of; }
CFIndex IOHIDValueGetIntegerValue(void *v) { return VALUE(v)->is; }
uint64_t IOHIDValueGetTimeStamp(void *v) { return VALUE(v)->at; }
CFIndex IOHIDValueGetLength(void *v) { return (IOHIDElementGetReportSize((__bridge void *)VALUE(v)->of) + 7) / 8; }
const uint8_t *IOHIDValueGetBytePtr(void *v) { return VALUE(v)->bytes; }
double IOHIDValueGetScaledValue(void *v, uint32_t how) { return VALUE(v)->is; }

#define QUEUE(x) ((__bridge KitHidQueue *)(x))
void *IOHIDQueueCreate(CFAllocatorRef a, void *d, CFIndex depth, uint32_t options) { KitHidQueue *q = [KitHidQueue new]; q->of = [NSMutableSet new]; q->values = [NSMutableArray new]; q->depth = depth; return (__bridge_retained void *)q; }
unsigned long IOHIDQueueGetTypeID(void) { return kind([KitHidQueue new]); }
void *IOHIDQueueGetDevice(void *q) { return (__bridge void *)pad(); }
CFIndex IOHIDQueueGetDepth(void *q) { return QUEUE(q)->depth; }
void IOHIDQueueSetDepth(void *q, CFIndex n) { QUEUE(q)->depth = n; }
void IOHIDQueueAddElement(void *q, void *e) { @synchronized (QUEUE(q)) { [QUEUE(q)->of addObject:ELEMENT(e)]; } }
void IOHIDQueueRemoveElement(void *q, void *e) { @synchronized (QUEUE(q)) { [QUEUE(q)->of removeObject:ELEMENT(e)]; } }
Boolean IOHIDQueueContainsElement(void *q, void *e) { @synchronized (QUEUE(q)) { return [QUEUE(q)->of containsObject:ELEMENT(e)]; } }
void IOHIDQueueStart(void *q) { QUEUE(q)->open = YES; }
void IOHIDQueueStop(void *q) { QUEUE(q)->open = NO; }
void *IOHIDQueueCopyNextValue(void *q) { @synchronized (QUEUE(q)) { KitHidValue *v = QUEUE(q)->values.firstObject; if (!v) return NULL; [QUEUE(q)->values removeObjectAtIndex:0]; return (__bridge_retained void *)v; } }
void *IOHIDQueueCopyNextValueWithTimeout(void *q, CFTimeInterval most) {
    CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + MIN(most, 1e9);
    for (void *v;;) { if ((v = IOHIDQueueCopyNextValue(q)) || CFAbsoluteTimeGetCurrent() >= end) return v; [NSThread sleepForTimeInterval:0.002]; }
}
void IOHIDQueueRegisterValueAvailableCallback(void *q, void (*f)(void *, int, void *), void *c) { QUEUE(q)->valuedFor = c; QUEUE(q)->ready = f; }
void IOHIDQueueScheduleWithRunLoop(void *q, CFRunLoopRef r, CFStringRef mode) { place(q, r, mode); }
void IOHIDQueueUnscheduleFromRunLoop(void *q, CFRunLoopRef r, CFStringRef mode) { unplace(q, r, mode); }
void IOHIDQueueSetDispatchQueue(void *q, dispatch_queue_t on) { QUEUE(q)->on = on; }
void IOHIDQueueSetCancelHandler(void *q, dispatch_block_t f) { QUEUE(q)->cancelled = f; }
void IOHIDQueueActivate(void *q) { QUEUE(q)->open = YES; }
void IOHIDQueueCancel(void *q) { cancel(q); }

/* The device's place in the registry. All others are iOS's. */
int IOObjectRetain(uint32_t o) { return o == Service ? 0 : ((int (*)(uint32_t))kit_real("IOObjectRetain"))(o); }
int IOObjectRelease(uint32_t o) { return o == Service ? 0 : ((int (*)(uint32_t))kit_real("IOObjectRelease"))(o); }
int IORegistryEntryGetRegistryEntryID(uint32_t o, uint64_t *to) { if (o != Service) return ((int (*)(uint32_t, uint64_t *))kit_real("IORegistryEntryGetRegistryEntryID"))(o, to); *to = entry; return 0; }
CFTypeRef IORegistryEntryCreateCFProperty(uint32_t o, CFStringRef key, CFAllocatorRef a, uint32_t options) {
    if (o != Service) return ((CFTypeRef (*)(uint32_t, CFStringRef, CFAllocatorRef, uint32_t))kit_real("IORegistryEntryCreateCFProperty"))(o, key, a, options);
    id x = pad()->about[(__bridge id)key];
    return x ? (__bridge_retained CFTypeRef)x : NULL;
}
int IORegistryEntryCreateCFProperties(uint32_t o, CFMutableDictionaryRef *to, CFAllocatorRef a, uint32_t options) {
    if (o != Service) return ((int (*)(uint32_t, CFMutableDictionaryRef *, CFAllocatorRef, uint32_t))kit_real("IORegistryEntryCreateCFProperties"))(o, to, a, options);
    *to = (__bridge_retained CFMutableDictionaryRef)pad()->about.mutableCopy;
    return 0;
}
