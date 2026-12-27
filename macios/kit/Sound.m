/* The Mac lists its sound devices, and a game plays to one of them. iOS plays to whatever the player chose, so there is
 * one device here, and the Mac's output units are iOS's. */
#import "Kit.h"
#import <AudioToolbox/AudioToolbox.h>
#import <AVFAudio/AVFAudio.h>
#import <CoreAudio/CoreAudioTypes.h>

typedef struct { uint32_t selector, scope, element; } Address;
enum { SYSTEM = 1, DEVICE = 2 };
static double rate(void) { double r = AVAudioSession.sharedInstance.sampleRate; return r > 0 ? r : 48000; }
static uint32_t frames(void) { return 512; }
static void all(BOOL on, int tries);
static void ready(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionInterruptionNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
            if ([n.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue] == AVAudioSessionInterruptionTypeEnded) all(YES, 6); }];
        [AVAudioSession.sharedInstance setCategory:AVAudioSessionCategoryPlayback error:nil]; [AVAudioSession.sharedInstance setActive:YES error:nil]; });
}
/* The answer's bytes, or nil where the device has no such property. Strings are handed over with a reference. */
static NSData *answer(uint32_t object, const Address *a, BOOL give) {
    #define BYTES(T, v) ({ T x = (v); [NSData dataWithBytes:&x length:sizeof x]; })
    if (object == SYSTEM) switch (a->selector) {
        case 'dev#': return BYTES(uint32_t, DEVICE);
        case 'dOut': case 'sOut': return BYTES(uint32_t, DEVICE);
        case 'dIn ': return BYTES(uint32_t, 0);
        case 'uidd': return BYTES(uint32_t, DEVICE);
        default: return nil;
    }
    if (object != DEVICE) return nil;
    BOOL in = a->scope == 'inpt';
    switch (a->selector) {
        case 'lnam': case 'lmak': return BYTES(CFTypeRef, give ? CFRetain(CFSTR("Transplant")) : NULL);
        case 'uid ': case 'muid': return BYTES(CFTypeRef, give ? CFRetain(CFSTR("TransplantOutput")) : NULL);
        case 'name': case 'makr': return [NSData dataWithBytes:"Transplant" length:11];
        case 'slay': case 'cbuf': if (in) return [NSMutableData dataWithLength:offsetof(AudioBufferList, mBuffers)]; else { AudioBufferList l = {1, {{2, frames() * 8, NULL}}}; return BYTES(AudioBufferList, l); }
        case 'nsrt': return BYTES(double, rate());
        case 'nsr#': { AudioValueRange r = {rate(), rate()}; return BYTES(AudioValueRange, r); }
        case 'fsiz': return BYTES(uint32_t, frames());
        case 'fsz#': { AudioValueRange r = {128, 4096}; return BYTES(AudioValueRange, r); }
        case 'ltnc': case 'saft': case 'gone': case 'mute': case 'hogm': return BYTES(uint32_t, a->selector == 'hogm' ? UINT32_MAX : 0);
        case 'livn': case 'goin': case 'dflt': case 'sflt': return BYTES(uint32_t, 1);
        case 'volm': case 'vmvc': return BYTES(float, 1);
        case 'tran': return BYTES(uint32_t, 'bltn');
        case 'stm#': return in ? NSData.data : BYTES(uint32_t, DEVICE + 1);
        case 'dch2': { uint32_t p[2] = {1, 2}; return [NSData dataWithBytes:p length:8]; }
        case 'sfmt': case 'pft ': { AudioStreamBasicDescription d = {rate(), kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 8, 1, 8, 2, 32, 0}; return BYTES(AudioStreamBasicDescription, d); }
        case 'srnd': { AudioChannelLayout l = {kAudioChannelLayoutTag_Stereo}; return BYTES(AudioChannelLayout, l); }
        default: return nil;
    }
}
Boolean kit_has(uint32_t o, const Address *a) __asm("_AudioObjectHasProperty");
Boolean kit_has(uint32_t o, const Address *a) { return answer(o, a, NO) != nil; }
OSStatus kit_settable(uint32_t o, const Address *a, Boolean *s) __asm("_AudioObjectIsPropertySettable");
OSStatus kit_settable(uint32_t o, const Address *a, Boolean *s) { if (s) *s = a->selector == 'fsiz'; return 0; }
OSStatus kit_size(uint32_t o, const Address *a, uint32_t qn, const void *q, uint32_t *n) __asm("_AudioObjectGetPropertyDataSize");
OSStatus kit_size(uint32_t o, const Address *a, uint32_t qn, const void *q, uint32_t *n) { NSData *d = answer(o, a, NO); if (!d) return 'who?'; if (n) *n = (uint32_t)d.length; return 0; }
OSStatus kit_get(uint32_t o, const Address *a, uint32_t qn, const void *q, uint32_t *n, void *out) __asm("_AudioObjectGetPropertyData");
OSStatus kit_get(uint32_t o, const Address *a, uint32_t qn, const void *q, uint32_t *n, void *out) {
    NSData *d = answer(o, a, YES);
    if (!d || !n || !out) return 'who?';
    *n = MIN(*n, (uint32_t)d.length);
    memcpy(out, d.bytes, *n);
    return 0;
}
OSStatus kit_set(uint32_t o, const Address *a, uint32_t qn, const void *q, uint32_t n, const void *in) __asm("_AudioObjectSetPropertyData");
OSStatus kit_set(uint32_t o, const Address *a, uint32_t qn, const void *q, uint32_t n, const void *in) { return 0; }
#define FINE(c, sym, ...) OSStatus c(__VA_ARGS__) __asm(sym); OSStatus c(__VA_ARGS__) { return 0; }
FINE(kit_listen, "_AudioObjectAddPropertyListener", uint32_t o, const Address *a, void *f, void *u)
FINE(kit_unlisten, "_AudioObjectRemovePropertyListener", uint32_t o, const Address *a, void *f, void *u)
FINE(kit_listenb, "_AudioObjectAddPropertyListenerBlock", uint32_t o, const Address *a, id q, id b)
FINE(kit_unlistenb, "_AudioObjectRemovePropertyListenerBlock", uint32_t o, const Address *a, id q, id b)
OSStatus kit_dget(uint32_t d, uint32_t ch, Boolean in, uint32_t p, uint32_t *n, void *out) __asm("_AudioDeviceGetProperty");
OSStatus kit_dget(uint32_t d, uint32_t ch, Boolean in, uint32_t p, uint32_t *n, void *out) { Address a = {p, in ? 'inpt' : 'outp', ch}; return kit_get(d, &a, 0, NULL, n, out); }
OSStatus kit_dinfo(uint32_t d, uint32_t ch, Boolean in, uint32_t p, uint32_t *n, Boolean *w) __asm("_AudioDeviceGetPropertyInfo");
OSStatus kit_dinfo(uint32_t d, uint32_t ch, Boolean in, uint32_t p, uint32_t *n, Boolean *w) { Address a = {p, in ? 'inpt' : 'outp', ch}; if (w) *w = false; return kit_size(d, &a, 0, NULL, n); }
OSStatus kit_hget(uint32_t p, uint32_t *n, void *out) __asm("_AudioHardwareGetProperty");
OSStatus kit_hget(uint32_t p, uint32_t *n, void *out) { Address a = {p, 'glob', 0}; return kit_get(SYSTEM, &a, 0, NULL, n, out); }
OSStatus kit_hinfo(uint32_t p, uint32_t *n, Boolean *w) __asm("_AudioHardwareGetPropertyInfo");
OSStatus kit_hinfo(uint32_t p, uint32_t *n, Boolean *w) { Address a = {p, 'glob', 0}; if (w) *w = false; return kit_size(SYSTEM, &a, 0, NULL, n); }

// ---- a callback of the device's own --------------------------------------------------------------------------------

typedef OSStatus (*Proc)(uint32_t, const AudioTimeStamp *, const AudioBufferList *, const AudioTimeStamp *, AudioBufferList *, const AudioTimeStamp *, void *);
typedef struct { Proc proc; void *user; AudioUnit unit; } Player;
static OSStatus play(void *ref, AudioUnitRenderActionFlags *f, const AudioTimeStamp *t, UInt32 bus, UInt32 n, AudioBufferList *out) {
    Player *p = ref;
    AudioBufferList none = {0};
    for (UInt32 i = 0; i < out->mNumberBuffers; i++) memset(out->mBuffers[i].mData, 0, out->mBuffers[i].mDataByteSize);
    return p->proc(DEVICE, t, &none, t, out, t, p->user);
}
OSStatus kit_proc(uint32_t d, Proc f, void *user, Player **id) __asm("_AudioDeviceCreateIOProcID");
OSStatus kit_proc(uint32_t d, Proc f, void *user, Player **out) {
    ready();
    AudioComponentDescription want = {'auou', 'rioc', 'appl', 0, 0};
    Player *p = calloc(1, sizeof *p);
    p->proc = f; p->user = user;
    OSStatus r = AudioComponentInstanceNew(((AudioComponent (*)(AudioComponent, const AudioComponentDescription *))kit_real("AudioComponentFindNext"))(NULL, &want), &p->unit);
    if (r) { free(p); return r; }
    AudioStreamBasicDescription s = {rate(), kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 8, 1, 8, 2, 32, 0};
    AURenderCallbackStruct c = {play, p};
    AudioUnitSetProperty(p->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &s, sizeof s);
    AudioUnitSetProperty(p->unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &c, sizeof c);
    *out = p;
    return AudioUnitInitialize(p->unit);
}
OSStatus kit_unproc(uint32_t d, Player *p) __asm("_AudioDeviceDestroyIOProcID");
OSStatus kit_unproc(uint32_t d, Player *p) { if (p) { AudioOutputUnitStop(p->unit); AudioComponentInstanceDispose(p->unit); free(p); } return 0; }
OSStatus kit_dstart(uint32_t d, Player *p) __asm("_AudioDeviceStart");
OSStatus kit_dstart(uint32_t d, Player *p) { return p ? AudioOutputUnitStart(p->unit) : 0; }
OSStatus kit_dstop(uint32_t d, Player *p) __asm("_AudioDeviceStop");
OSStatus kit_dstop(uint32_t d, Player *p) { return p ? AudioOutputUnitStop(p->unit) : 0; }

// ---- output units and queues ---------------------------------------------------------------------------------------

AudioComponent kit_find(AudioComponent after, const AudioComponentDescription *d) __asm("_AudioComponentFindNext");
AudioComponent kit_find(AudioComponent after, const AudioComponentDescription *d) {
    AudioComponentDescription mine = *d;
    if (mine.componentType == 'auou' && (mine.componentSubType == 'def ' || mine.componentSubType == 'ahal' || mine.componentSubType == 'sys ')) { ready(); mine.componentSubType = 'rioc'; }
    return ((AudioComponent (*)(AudioComponent, const AudioComponentDescription *))kit_real("AudioComponentFindNext"))(after, &mine);
}
/* What plays, or would if the app were in front. iOS and the library stop it, and it goes on after them. */
static NSMutableDictionary<NSNumber *, NSNumber *> *outputs;       // the unit or queue, and whether it is a queue
static BOOL quiet, over;
static dispatch_queue_t changes(void) { static dispatch_queue_t q; static dispatch_once_t once; dispatch_once(&once, ^{ q = dispatch_queue_create("transplant.sound", DISPATCH_QUEUE_SERIAL); outputs = [NSMutableDictionary new]; }); return q; }
static OSStatus run(void *it, BOOL queue, BOOL on) {
    if (queue) return on ? ((OSStatus (*)(AudioQueueRef, const AudioTimeStamp *))kit_real("AudioQueueStart"))(it, NULL) : ((OSStatus (*)(AudioQueueRef))kit_real("AudioQueuePause"))(it);
    return ((OSStatus (*)(AudioUnit))kit_real(on ? "AudioOutputUnitStart" : "AudioOutputUnitStop"))(it);
}
static OSStatus begin(void *it, BOOL queue) {
    ready();
    __block BOOL wait;
    dispatch_sync(changes(), ^{ outputs[@((uintptr_t)it)] = @(queue); wait = quiet; });
    return wait ? 0 : run(it, queue, YES);
}
static void forget(void *it) { dispatch_sync(changes(), ^{ [outputs removeObjectForKey:@((uintptr_t)it)]; }); }
static void all(BOOL on, int tries) {
    dispatch_async(changes(), ^{
        if (quiet == on) return;                    // it changed again meanwhile
        NSError *no = nil;
        if (on) [AVAudioSession.sharedInstance setActive:YES error:&no];
        __block OSStatus bad = 0;
        [outputs enumerateKeysAndObjectsUsingBlock:^(NSNumber *it, NSNumber *queue, BOOL *stop) { OSStatus r = run((void *)it.unsignedLongValue, queue.boolValue, on); if (r) bad = r; }];
        if (!no && !bad) SAY(@"sound %@, %lu outputs", on ? @"plays again" : @"paused", (unsigned long)outputs.count);
        if (on && (no || bad) && tries) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), changes(), ^{ all(YES, tries - 1); });
        else if (on && (no || bad)) SAY(@"sound did not start again: %ld, %d", (long)no.code, (int)bad);
    });
}
void kit_sound(BOOL on) {
    dispatch_async(changes(), ^{ quiet = over || !on; });
    all(on, 6);
}
/* The game is over. The app may still say that it is in front, so what played is forgotten as well. */
void kit_silence(void) {
    dispatch_sync(changes(), ^{
        quiet = YES;
        [outputs enumerateKeysAndObjectsUsingBlock:^(NSNumber *it, NSNumber *queue, BOOL *stop) { run((void *)it.unsignedLongValue, queue.boolValue, NO); }];
        [outputs removeAllObjects];
        over = YES;
    });
}
OSStatus kit_ustart(AudioUnit u) __asm("_AudioOutputUnitStart");
OSStatus kit_ustart(AudioUnit u) { return begin(u, NO); }
OSStatus kit_ustop(AudioUnit u) __asm("_AudioOutputUnitStop");
OSStatus kit_ustop(AudioUnit u) { forget(u); return run(u, NO, NO); }
OSStatus kit_uend(AudioUnit u) __asm("_AudioComponentInstanceDispose");
OSStatus kit_uend(AudioUnit u) { forget(u); return ((OSStatus (*)(AudioUnit))kit_real("AudioComponentInstanceDispose"))(u); }
OSStatus kit_qstart(AudioQueueRef q, const AudioTimeStamp *at) __asm("_AudioQueueStart");
OSStatus kit_qstart(AudioQueueRef q, const AudioTimeStamp *at) { return begin(q, YES); }
OSStatus kit_qpause(AudioQueueRef q) __asm("_AudioQueuePause");
OSStatus kit_qpause(AudioQueueRef q) { forget(q); return run(q, YES, NO); }
OSStatus kit_qstop(AudioQueueRef q, Boolean now) __asm("_AudioQueueStop");
OSStatus kit_qstop(AudioQueueRef q, Boolean now) { forget(q); return ((OSStatus (*)(AudioQueueRef, Boolean))kit_real("AudioQueueStop"))(q, now); }
OSStatus kit_qend(AudioQueueRef q, Boolean now) __asm("_AudioQueueDispose");
OSStatus kit_qend(AudioQueueRef q, Boolean now) { forget(q); return ((OSStatus (*)(AudioQueueRef, Boolean))kit_real("AudioQueueDispose"))(q, now); }
OSStatus kit_unit_set(AudioUnit u, UInt32 p, UInt32 scope, UInt32 e, const void *d, UInt32 n) __asm("_AudioUnitSetProperty");
OSStatus kit_unit_set(AudioUnit u, UInt32 p, UInt32 scope, UInt32 e, const void *d, UInt32 n) {
    if (p == 2000) return 0;                        // which device to play to
    return ((OSStatus (*)(AudioUnit, UInt32, UInt32, UInt32, const void *, UInt32))kit_real("AudioUnitSetProperty"))(u, p, scope, e, d, n);
}
OSStatus kit_unit_get(AudioUnit u, UInt32 p, UInt32 scope, UInt32 e, void *d, UInt32 *n) __asm("_AudioUnitGetProperty");
OSStatus kit_unit_get(AudioUnit u, UInt32 p, UInt32 scope, UInt32 e, void *d, UInt32 *n) {
    if (p == 2000 && d && n && *n >= 4) { *(uint32_t *)d = DEVICE; *n = 4; return 0; }
    return ((OSStatus (*)(AudioUnit, UInt32, UInt32, UInt32, void *, UInt32 *))kit_real("AudioUnitGetProperty"))(u, p, scope, e, d, n);
}
OSStatus kit_queue_set(AudioQueueRef q, UInt32 p, const void *d, UInt32 n) __asm("_AudioQueueSetProperty");
OSStatus kit_queue_set(AudioQueueRef q, UInt32 p, const void *d, UInt32 n) {
    ready();
    if (p == 'aqcd') return 0;
    return ((OSStatus (*)(AudioQueueRef, UInt32, const void *, UInt32))kit_real("AudioQueueSetProperty"))(q, p, d, n);
}
