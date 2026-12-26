#import "NearbyOut.h"
#import "NearbyWire.h"
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

static NSError *fail(NSString *s) { return [NSError errorWithDomain:@"DaisyNearby" code:1 userInfo:@{NSLocalizedDescriptionKey: s}]; }

/* A connection for a thread that waits for each step. close, from anywhere, ends every wait. */
@interface DaisyWire : NSObject
@property(readonly) BOOL strange;                           /* the other one does not know this key */
- (instancetype)initTo:(nw_endpoint_t)to keys:(NSArray *)keys as:(NSString *)ident;
- (BOOL)open;
- (BOOL)say:(NSDictionary *)m;
- (BOOL)pour:(NSData *)d;
- (NSDictionary *)hear;                                     /* nil: it is lost */
- (void)close;
@end
@implementation DaisyWire { nw_connection_t _c; dispatch_queue_t _q; dispatch_semaphore_t _open; NSMutableArray<dispatch_semaphore_t> *_waits; BOOL _ready, _over; }
- (instancetype)initTo:(nw_endpoint_t)to keys:(NSArray *)keys as:(NSString *)ident {
    self = [super init];
    _c = nw_connection_create(to, parameters(keys, ident));
    _q = dispatch_queue_create("daisy.nearby.out", DISPATCH_QUEUE_SERIAL);
    _open = dispatch_semaphore_create(0);
    _waits = [NSMutableArray array];
    return self;
}
- (BOOL)open {
    nw_connection_set_queue(_c, _q);
    __weak typeof(self) weak = self;
    nw_connection_set_state_changed_handler(_c, ^(nw_connection_state_t s, nw_error_t e) {
        typeof(self) me = weak;
        if (!me) return;
        if (e && nw_error_get_error_domain(e) == nw_error_domain_tls) { me->_strange = YES; [me end]; }
        else if (s == nw_connection_state_ready) { me->_ready = YES; dispatch_semaphore_signal(me->_open); }
        else if (s == nw_connection_state_failed || s == nw_connection_state_cancelled) [me end];
    });
    nw_connection_start(_c);
    dispatch_semaphore_wait(_open, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
    if (!_ready || _over) { [self close]; return NO; }
    return YES;
}
- (void)end {                                               // on _q
    if (_over) return;
    _over = YES;
    nw_connection_cancel(_c);
    dispatch_semaphore_signal(_open);
    for (dispatch_semaphore_t s in _waits) dispatch_semaphore_signal(s);
}
- (void)close { dispatch_async(_q, ^{ [self end]; }); }
- (void)wait:(void (^)(dispatch_semaphore_t))what {
    dispatch_semaphore_t s = dispatch_semaphore_create(0);
    dispatch_sync(_q, ^{ [self->_waits addObject:s]; if (self->_over) dispatch_semaphore_signal(s); else what(s); });
    dispatch_semaphore_wait(s, DISPATCH_TIME_FOREVER);
    dispatch_sync(_q, ^{ [self->_waits removeObjectIdenticalTo:s]; });
}
- (BOOL)say:(NSDictionary *)m { [self wait:^(dispatch_semaphore_t s) { sendMessage(self->_c, m, ^{ dispatch_semaphore_signal(s); }); }]; return !_over; }
- (BOOL)pour:(NSData *)d {
    [self wait:^(dispatch_semaphore_t s) {
        nw_connection_send(self->_c, dispatch_data_create(d.bytes, d.length, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT), NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, true, ^(nw_error_t e) {
            if (e) [self end];
            dispatch_semaphore_signal(s);
        });
    }];
    return !_over;
}
- (NSDictionary *)hear {
    __block NSDictionary *got = nil;
    [self wait:^(dispatch_semaphore_t s) { message(self->_c, ^(NSDictionary *m) { got = m; if (!m) [self end]; dispatch_semaphore_signal(s); }); }];
    return got;
}
@end

// ---------------------------------------------------------------- pairing

NSDictionary *daisy_pair(nw_endpoint_t to, NSString *ident, NSString *name, NSString *model, BOOL (^ask)(NSString *, NSString *), dispatch_block_t agreed, void (^began)(dispatch_block_t), NSString **why) {
    static NSString *const stopped = @"Pairing stopped. Keep Your Devices open on both, and try again.";
    DaisyWire *w = [[DaisyWire alloc] initTo:to keys:nil as:ident];
    began(^{ [w close]; });
    *why = stopped;
    id key = CFBridgingRelease(SecKeyCreateRandomKey((__bridge CFDictionaryRef)curve(), NULL));
    SecKeyRef open = key ? SecKeyCopyPublicKey((__bridge SecKeyRef)key) : NULL;
    NSData *own = open ? CFBridgingRelease(SecKeyCopyExternalRepresentation(open, NULL)) : nil, *nonce = randomBytes(32);
    if (open) CFRelease(open);
    if (!own || !nonce || ![w open]) return nil;
    NSDictionary *found = nil, *m = [w say:@{@"v": @1, @"id": ident, @"name": name, @"model": model, @"commit": base64(sha(@[own, nonce]))}] ? [w hear] : nil;
    NSString *its = text(m, @"id", 80), *called = text(m, @"name", 80);
    NSData *theirs = bytes(m, @"key", 65), *n = bytes(m, @"nonce", 32), *secret = theirs ? agree((__bridge SecKeyRef)key, theirs) : nil;
    if (text(m, @"error", 400)) *why = m[@"error"];
    else if (m && (!its || !called || !n || !secret)) *why = @"That device has another version of Transplant. Update both.";
    else if (m && [w say:@{@"key": base64(own), @"nonce": base64(nonce)}]) {
        NSData *root = mac(sha(@[utf(@"transplant pairing 1"), utf(ident), utf(name), own, nonce, utf(its), utf(called), theirs, n]), secret);
        uint64_t d;
        [mac(root, utf(@"number")) getBytes:&d length:8];
        if (!ask(called, [NSString stringWithFormat:@"%06llu", CFSwapInt64BigToHost(d) % 1000000])) *why = @"";
        else if ([w say:@{@"ok": base64(mac(root, utf(@"mac")))}]) {        // of the one that began, whatever it is
            agreed();
            NSDictionary *yes = [w hear];
            if (same(bytes(yes, @"ok", 32), mac(root, utf(@"device")))) found = @{@"id": its, @"name": called, @"model": text(m, @"model", 40) ?: @"", @"key": mac(root, utf(@"key"))};
            else if (text(yes, @"error", 400)) *why = yes[@"error"];
        }
    }
    [w close];
    return found;
}

// ---------------------------------------------------------------- sending

@implementation DaisyParcel @end

@implementation DaisySending {
    NSArray<DaisyParcel *> *_parcels;
    NSString *_me, *_name;
    nw_endpoint_t (^_at)(void);
    dispatch_block_t _changed;
    dispatch_queue_t _thread;
    DaisyWire *_wire;                                       // under @synchronized (self), with _halt
    BOOL _halt;
    BOOL _asked;
    int _next;                                              // the thread's
    NSMutableDictionary<NSNumber *, NSArray *> *_made;      // parcel -> file, sum, piece, pieces, size
}
- (instancetype)initWith:(NSArray<DaisyParcel *> *)parcels title:(NSString *)title to:(NSDictionary *)peer as:(NSString *)ident called:(NSString *)name at:(nw_endpoint_t (^)(void))at changed:(dispatch_block_t)changed {
    self = [super init];
    _parcels = parcels; _title = title; _peer = peer; _me = ident; _name = name; _at = at; _changed = changed;
    _game = parcels.firstObject.game;
    _of = (int)parcels.count; _part = 1; _total = 1;
    _made = [NSMutableDictionary dictionary];
    _thread = dispatch_queue_create("daisy.nearby.sending", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    _asked = YES;
    dispatch_async(_thread, ^{ [self run]; });
    return self;
}
- (BOOL)over { return _is == OutDone || _is == OutFailed; }
- (void)is:(DaisyOutIs)is why:(NSString *)why {
    dispatch_async(dispatch_get_main_queue(), ^{ if (self->_is == OutPaused && is != OutConnecting) return; self->_is = is; self->_why = why; if (is != OutSending) self->_left = 0; self->_changed(); });
}
- (void)done:(unsigned long long)done of:(unsigned long long)total left:(double)left { dispatch_async(dispatch_get_main_queue(), ^{ self->_done = done; self->_total = total; self->_left = left; self->_changed(); }); }
- (BOOL)halted { @synchronized (self) { return _halt; } }
- (void)halt { @synchronized (self) { _halt = YES; [_wire close]; } }
- (void)pause { if (self.over || _is == OutPaused || _is == OutChecking) return; [self halt]; _is = OutPaused; _why = nil; _changed(); [self tellThem:@"pause"]; }
- (void)resume {
    if (_is != OutPaused) return;
    _is = OutConnecting;
    _changed();
    dispatch_async(_thread, ^{ @synchronized (self) { self->_halt = NO; } self->_asked = YES; [self run]; });
}
- (void)cancel { if (self.over) return; [self halt]; _is = OutFailed; _why = @""; _changed(); [self tellThem:@"stop"]; dispatch_async(_thread, ^{ [self clean]; }); }
- (void)clean { for (DaisyParcel *p in _parcels) { if (p.over) p.over(); p.over = nil; } }
/* So the device can say why nothing comes. It does well without. */
- (void)tellThem:(NSString *)word {
    nw_endpoint_t to = _at();
    if (!to) return;
    dispatch_async(_thread, ^{
        DaisyWire *w = [[DaisyWire alloc] initTo:to keys:@[self->_peer] as:self->_me];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [w close]; });
        if ([w open] && [w say:@{@"v": @1, @"id": self->_me, @"name": self->_name, @"new": @YES}] && [w hear][@"pieces"] && [w say:@{@"op": word}]) [w hear];
        [w close];
    });
}
/* What Sums.of in app/transplant/Nearby.swift does: the sum of the file and of each of its pieces. */
- (NSArray *)sumsOf:(NSURL *)u error:(NSError **)error {
    int fd = open(u.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    struct stat st;
    if (fd < 0 || fstat(fd, &st) || !st.st_size) { if (fd >= 0) close(fd); *error = fail([u.lastPathComponent stringByAppendingString:@" could not be read."]); return nil; }
    fcntl(fd, F_NOCACHE, 1);
    unsigned long long size = (unsigned long long)st.st_size, piece = MAX(16ull << 20, (size + 4095) / 4096), at = 0, in = 0;
    CC_SHA256_CTX all, one;
    CC_SHA256_Init(&all);
    CC_SHA256_Init(&one);
    NSMutableData *b = [NSMutableData dataWithLength:4 << 20], *pieces = [NSMutableData data];
    uint8_t h[32];
    CFAbsoluteTime said = 0;
    while (at < size && ![self halted]) {
        ssize_t n = read(fd, b.mutableBytes, (size_t)MIN((unsigned long long)b.length, piece - in));
        if (n <= 0) break;
        CC_SHA256_Update(&all, b.bytes, (CC_LONG)n);
        CC_SHA256_Update(&one, b.bytes, (CC_LONG)n);
        at += (unsigned long long)n;
        in += (unsigned long long)n;
        if (in == piece || at == size) { CC_SHA256_Final(h, &one); [pieces appendBytes:h length:32]; CC_SHA256_Init(&one); in = 0; }
        if (CFAbsoluteTimeGetCurrent() - said > .15) { said = CFAbsoluteTimeGetCurrent(); [self done:at of:size left:0]; }
    }
    close(fd);
    if (at != size) { *error = fail([u.lastPathComponent stringByAppendingString:@" could not be read."]); return nil; }
    CC_SHA256_Final(h, &all);
    NSMutableString *s = [NSMutableString string];
    for (int i = 0; i < 32; i++) [s appendFormat:@"%02x", h[i]];
    return @[u, s, @(piece), pieces, @(size)];
}
- (BOOL)rest:(double)seconds why:(NSString *)why {
    [self is:OutWaiting why:why];
    for (int i = 0; i < seconds * 5; i++) { if ([self halted]) return NO; usleep(200000); }
    return ![self halted];
}
- (void)run {
    NSString *them = _peer[@"name"];
    int tries = 0, closed = 0;
    NSError *e = nil;
    while (_next < (int)_parcels.count && ![self halted]) @autoreleasepool {
        for (int i = _next; i < (int)_parcels.count; i++) {  // all that is left, so that one connection takes them
            if (_made[@(i)]) continue;
            [self is:OutPreparing why:nil];
            dispatch_async(dispatch_get_main_queue(), ^{ self->_part = i + 1; });
            NSURL *u = _parcels[(NSUInteger)i].file(^(unsigned long long done, unsigned long long total) { [self done:done of:total left:0]; }, &e);
            NSArray *made = u && ![self halted] ? [self sumsOf:u error:&e] : nil;
            if ([self halted]) return;
            if (!made) { [self is:OutFailed why:e.localizedDescription ?: @"The game could not be read."]; [self clean]; return; }
            _made[@(i)] = made;
        }
        nw_endpoint_t to = _at();
        if (!to) { if (![self rest:1 why:[NSString stringWithFormat:@"%@ is not nearby. It goes on when Transplant is open there", them]]) return; continue; }
        [self is:OutConnecting why:nil];
        DaisyWire *w = [[DaisyWire alloc] initTo:to keys:@[_peer] as:_me];
        @synchronized (self) { _wire = w; if (_halt) return; }
        NSString *lost = nil, *later = nil, *no = nil;
        BOOL adding = NO;
        [self over:w lost:&lost later:&later no:&no adding:&adding tries:&tries];
        [w close];
        if ([self halted]) return;
        if (no) { [self is:OutFailed why:no]; [self clean]; return; }
        if (later) { if (![self rest:5 why:later]) return; continue; }
        if (!lost) continue;
        if (adding && ++closed > 2) { [self is:OutFailed why:[NSString stringWithFormat:@"Transplant closed on %@ each time it added the game. All of it is there, so it is not sent again.", them]]; [self clean]; return; }
        tries++;
        if (![self rest:MIN(2 * tries, 15) why:[NSString stringWithFormat:@"The connection to %@ was lost. It goes on by itself", them]]) return;
    }
    if ([self halted]) return;
    [self clean];
    [self is:OutDone why:nil];
}
- (void)over:(DaisyWire *)w lost:(NSString *__strong *)lost later:(NSString *__strong *)later no:(NSString *__strong *)no adding:(BOOL *)adding tries:(int *)tries {
    *lost = @"";
    if (![w open]) { if (w.strange) *no = [_peer[@"name"] stringByAppendingString:@" no longer knows this device. Forget it here and pair again."]; return; }
    NSDictionary *hello = @{@"v": @1, @"id": _me, @"name": _name, @"again": @(!_asked), @"new": @(_asked), @"pieces": @1}, *m = [w say:hello] ? [w hear] : nil;
    if (m) _asked = NO;
    while ([m[@"paused"] boolValue]) { [self is:OutWaiting why:[@"Paused on " stringByAppendingString:_peer[@"name"]]]; m = [w hear]; }
    BOOL (^bad)(NSDictionary *) = ^BOOL(NSDictionary *d) {
        NSString *s = text(d, @"error", 400);
        if (s) { if ([d[@"later"] boolValue]) *later = s; else *no = s; }
        return !d || s;
    };
    if (bad(m)) return;
    for (; _next < (int)_parcels.count; _next++) {
        DaisyParcel *p = _parcels[(NSUInteger)_next];
        NSArray *f = _made[@(_next)];
        int part = _next + 1;
        unsigned long long size = [f[4] unsignedLongLongValue];
        dispatch_async(dispatch_get_main_queue(), ^{ self->_part = part; });
        NSMutableDictionary *put = [@{@"op": @"put", @"kind": p.kind, @"name": [f[0] lastPathComponent], @"size": f[4], @"sha256": f[1], @"game": p.game, @"title": _title, @"part": @(part), @"of": @(_of), @"piece": f[2], @"pieces": base64(f[3])} mutableCopy];
        if (p.abi) put[@"abi"] = p.abi;
        if (p.room > size) put[@"room"] = @(p.room);
        m = [w say:put] ? [w hear] : nil;
        if (bad(m)) return;
        if ([m[@"same"] boolValue] || [m[@"ok"] boolValue]) continue;
        unsigned long long at = [m[@"have"] isKindOfClass:NSNumber.class] ? [m[@"have"] unsignedLongLongValue] : UINT64_MAX, from = at;
        if (at > size) return;
        int fd = open([f[0] fileSystemRepresentation], O_RDONLY | O_CLOEXEC);
        if (fd < 0) { *no = @"The file is no longer there."; return; }
        fcntl(fd, F_NOCACHE, 1);
        [self done:at of:size left:0];
        [self is:OutSending why:nil];
        CFAbsoluteTime began = CFAbsoluteTimeGetCurrent(), said = began;
        NSMutableData *b = [NSMutableData dataWithLength:CHUNK];
        while (at < size) @autoreleasepool {
            ssize_t n = pread(fd, b.mutableBytes, (size_t)MIN(size - at, (unsigned long long)CHUNK), (off_t)at);
            if (n <= 0) { *no = @"The file changed while it was sent. Send it again."; break; }
            if (![w pour:[NSData dataWithBytes:b.bytes length:(size_t)n]]) break;
            at += (unsigned long long)n;
            *tries = 0;
            CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
            if (now - said > .2) { said = now; [self done:at of:size left:now - began > 2 && at > from ? (double)(size - at) * (now - began) / (double)(at - from) : 0]; }
        }
        close(fd);
        if (at < size) return;
        [self done:size of:size left:0];
        [self is:OutChecking why:nil];
        *adding = YES;
        m = [w hear];
        if (bad(m) || ![m[@"ok"] boolValue]) return;
        *adding = NO;
    }
    *lost = nil;
}
@end
