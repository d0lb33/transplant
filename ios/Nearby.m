#import "Nearby.h"
#import "NearbyWire.h"
#import "SyncLink.h"
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

NSNotificationName const DaisyNearbyChanged = @"DaisyNearbyChanged";
static const char *const pairService = "_transplant-pair._tcp", *const sendService = "_transplant._tcp";

// ---------------------------------------------------------------- the devices this one knows

#ifdef DAISY_NEARBY_TEST                                    // tests/ios/nearby.m: a command line has no keychain of its own
static NSMutableDictionary<NSString *, NSData *> *kept;
static NSURL *keptIn(void) { return [NSURL fileURLWithPath:[@(getenv("DAISY_NEARBY_TEST_DIR")) stringByAppendingPathComponent:@"kept.plist"]]; }
static BOOL keep(NSString *ident, NSData *d) { @synchronized (DaisyNearby.class) { kept = kept ?: [NSMutableDictionary dictionary]; kept[ident] = d; return [kept writeToURL:keptIn() error:nil]; } }
static NSArray<NSData *> *keptOnes(void) { @synchronized (DaisyNearby.class) { kept = kept ?: [[NSDictionary dictionaryWithContentsOfURL:keptIn() error:nil] mutableCopy]; return kept.allValues ?: @[]; } }
#else
static NSDictionary *item(NSString *ident) {
    NSMutableDictionary *q = [@{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword, (__bridge id)kSecAttrService: @"Transplant paired Mac"} mutableCopy];
    if (ident) q[(__bridge id)kSecAttrAccount] = ident;
    return q;
}
/* An app signed without a keychain group has no keychain. The pairings are then in a file that is locked with the device. */
static NSURL *without(void) {
    NSURL *u = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    [NSFileManager.defaultManager createDirectoryAtURL:u withIntermediateDirectories:YES attributes:nil error:nil];
    return [u URLByAppendingPathComponent:@"Paired Macs.plist"];
}
static BOOL keepWithout(NSString *ident, NSData *d) {
    NSMutableDictionary *all = [[NSDictionary dictionaryWithContentsOfURL:without() error:nil] mutableCopy] ?: [NSMutableDictionary dictionary];
    if (!d && !all[ident]) return YES;
    all[ident] = d;
    NSData *file = [NSPropertyListSerialization dataWithPropertyList:all format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    NSURL *u = without();
    BOOL ok = [file writeToURL:u options:NSDataWritingAtomic | NSDataWritingFileProtectionComplete error:nil];
    [u setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    return ok;
}
static BOOL keep(NSString *ident, NSData *d) {
    SecItemDelete((__bridge CFDictionaryRef)item(ident));
    keepWithout(ident, nil);
    if (!d) return YES;
    NSMutableDictionary *q = [item(ident) mutableCopy];
    q[(__bridge id)kSecValueData] = d;
    q[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly;
    OSStatus s = SecItemAdd((__bridge CFDictionaryRef)q, NULL);
    if (!s) return YES;
    BOOL ok = keepWithout(ident, d);
    fprintf(stderr, "Transplant nearby: no keychain (%d), the pairing is %s\n", (int)s, ok ? "in a file" : "lost");
    return ok;
}
static NSArray<NSData *> *keptOnes(void) {
    NSMutableDictionary *q = [item(nil) mutableCopy];
    q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitAll;
    q[(__bridge id)kSecReturnAttributes] = @YES;
    CFTypeRef found = NULL;
    NSMutableArray *all = [NSMutableArray arrayWithArray:[NSDictionary dictionaryWithContentsOfURL:without() error:nil].allValues ?: @[]];
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &found)) return all;
    for (NSDictionary *a in CFBridgingRelease(found)) {     // the data of all at once is not given everywhere
        NSMutableDictionary *one = [item(a[(__bridge id)kSecAttrAccount]) mutableCopy];
        one[(__bridge id)kSecReturnData] = @YES;
        CFTypeRef d = NULL;
        if (!SecItemCopyMatching((__bridge CFDictionaryRef)one, &d)) [all addObject:CFBridgingRelease(d)];
    }
    return all;
}
#endif
static NSArray<NSDictionary *> *knownMacs(void) {           // id, name, key
    NSMutableArray *all = [NSMutableArray array];
    for (NSData *d in keptOnes()) {
        NSDictionary *m = [NSPropertyListSerialization propertyListWithData:d options:0 format:NULL error:nil];
        if ([m isKindOfClass:NSDictionary.class] && text(m, @"id", 80) && [m[@"key"] isKindOfClass:NSData.class] && [m[@"key"] length] == KEY) [all addObject:m];
    }
    return [all sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [a[@"name"] localizedStandardCompare:b[@"name"]]; }];
}
static NSString *ownID(void) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSString *s = [d stringForKey:@"DaisyNearbyID"];
    if (!s) [d setObject:s = NSUUID.UUID.UUIDString forKey:@"DaisyNearbyID"];
    return s;
}

// ---------------------------------------------------------------- files on their way

static void dropped(NSString *sum);
static NSURL *incoming(void) {
    NSURL *u = [[NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"Incoming" isDirectory:YES];
#ifdef DAISY_NEARBY_TEST
    u = [NSURL fileURLWithPath:@(getenv("DAISY_NEARBY_TEST_DIR")) isDirectory:YES];
#endif
    [NSFileManager.defaultManager createDirectoryAtURL:u withIntermediateDirectories:YES attributes:nil error:nil];
    [u setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    return u;
}
static void sweep(NSURL *folder, NSString *but) {           // parts that nobody came back for
    for (NSURL *u in [NSFileManager.defaultManager contentsOfDirectoryAtURL:folder includingPropertiesForKeys:@[NSURLContentModificationDateKey] options:0 error:nil]) {
        NSDate *d = nil;
        [u getResourceValue:&d forKey:NSURLContentModificationDateKey error:nil];
        if (![u.lastPathComponent.stringByDeletingPathExtension isEqual:but] && ![u.pathExtension isEqual:@"plist"] && -d.timeIntervalSinceNow > 7 * 86400) dropped(u.lastPathComponent.stringByDeletingPathExtension);
    }
}
/* What is here of a file, by its sum: its bytes (.part), what it is (.plist), and how many of its pieces are good (.good). */
static NSURL *hereOf(NSString *sum, NSString *ending) { return [incoming() URLByAppendingPathComponent:[sum stringByAppendingPathExtension:ending]]; }
static void dropped(NSString *sum) { for (NSString *e in @[@"plist", @"good", @"part"]) [NSFileManager.defaultManager removeItemAtURL:hereOf(sum, e) error:nil]; }
static BOOL settled(int fd) {                               // on the disk before what is written after it
#ifdef F_BARRIERFSYNC
    if (!fcntl(fd, F_BARRIERFSYNC)) return YES;
#endif
    return !fsync(fd);
}
static void sleeps(NSString *sum, BOOL yes) {               // one that the person stopped does not show again by itself
    NSMutableDictionary *d = [[NSDictionary dictionaryWithContentsOfURL:hereOf(sum, @"plist") error:nil] mutableCopy];
    if (!d || [d[@"asleep"] boolValue] == yes) return;
    d[@"asleep"] = @(yes);
    [d writeToURL:hereOf(sum, @"plist") error:nil];
}

/* A file that comes in. Its bytes go straight to the disk. */
@interface DaisyPart : NSObject
@property(nonatomic, readonly) unsigned long long have;     /* good bytes that are here */
@property(nonatomic, readonly) BOOL bad;                    /* a piece was not what the Mac said */
- (instancetype)initWith:(NSDictionary *)what from:(NSString *)mac piece:(unsigned long long)piece sums:(NSData *)sums;
- (BOOL)write:(const uint8_t *)p length:(size_t)n;
- (void)close;
@end
@implementation DaisyPart { int _fd, _good; unsigned long long _size, _piece, _in; NSData *_sums; CC_SHA256_CTX _x; }
- (instancetype)initWith:(NSDictionary *)what from:(NSString *)mac piece:(unsigned long long)piece sums:(NSData *)sums {
    if (!(self = [super init])) return nil;
    NSString *sum = what[@"sha256"];
    _size = [what[@"size"] unsignedLongLongValue];
    _piece = piece;
    _sums = sums;
    _good = -1;
    struct stat st;
    NSURL *file = hereOf(sum, @"part"), *paper = hereOf(sum, @"plist");
    unsigned long long there = !stat(file.fileSystemRepresentation, &st) ? (unsigned long long)st.st_size : 0;
    _fd = open(file.fileSystemRepresentation, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
    if (_fd < 0) return nil;
    if (!sums) _have = there > _size ? 0 : there;           // an older Mac: checked at the end
    else {
        NSMutableDictionary *was = [[NSDictionary dictionaryWithContentsOfURL:paper error:nil] mutableCopy];
        BOOL known = [was[@"pieces"] isEqual:sums] && [was[@"piece"] unsignedLongLongValue] == piece;
        _good = open(hereOf(sum, @"good").fileSystemRepresentation, O_RDWR | O_CREAT | O_CLOEXEC | (known ? 0 : O_TRUNC), 0600);
        uint64_t n = 0;
        if (_good < 0) return nil;
        if (known && pread(_good, &n, sizeof n, 0) != sizeof n) n = 0;
        n = MIN(n, sums.length / 32);
        while (n && (MIN(n * piece, _size) > there || ![self holds:n - 1])) n--;       // the disk is asked, not only the note about it
        _have = MIN(n * piece, _size);
        NSDictionary *now = @{@"what": what, @"from": mac ?: @"", @"piece": @(piece), @"pieces": sums};
        if (![now writeToURL:paper error:nil]) return nil;
    }
    if (ftruncate(_fd, (off_t)_have) || lseek(_fd, (off_t)_have, SEEK_SET) < 0) return nil;
    CC_SHA256_Init(&_x);
    return self;
}
- (void)dealloc { [self close]; }
- (void)close { if (_fd >= 0) close(_fd); if (_good >= 0) close(_good); _fd = _good = -1; }
- (BOOL)holds:(uint64_t)i {
    NSMutableData *b = [NSMutableData dataWithLength:CHUNK];
    CC_SHA256_CTX x;
    CC_SHA256_Init(&x);
    for (unsigned long long at = i * _piece, end = MIN(at + _piece, _size); at < end;) {
        ssize_t n = pread(_fd, b.mutableBytes, (size_t)MIN(end - at, (unsigned long long)CHUNK), (off_t)at);
        if (n <= 0) return NO;
        CC_SHA256_Update(&x, b.bytes, (CC_LONG)n);
        at += (unsigned long long)n;
    }
    uint8_t h[32];
    CC_SHA256_Final(h, &x);
    return !memcmp(h, (const uint8_t *)_sums.bytes + 32 * i, 32);
}
- (BOOL)write:(const uint8_t *)p length:(size_t)n {
    while (n) {
        size_t k = _sums ? (size_t)MIN((unsigned long long)n, _piece - _in) : n;
        for (size_t w = 0; w < k;) {
            ssize_t r = write(_fd, p + w, k - w);
            if (r < 0 && errno == EINTR) continue;
            if (r <= 0) return NO;
            w += (size_t)r;
        }
        _have += k; p += k; n -= k;
        if (!_sums) continue;
        CC_SHA256_Update(&_x, p - k, (CC_LONG)k);
        _in += k;
        if (_in < _piece && _have < _size) continue;
        uint8_t h[32];
        CC_SHA256_Final(h, &_x);
        CC_SHA256_Init(&_x);
        uint64_t done = (_have + _piece - 1) / _piece;
        _in = 0;
        if (memcmp(h, (const uint8_t *)_sums.bytes + 32 * (done - 1), 32)) { _bad = YES; return NO; }
        if (!settled(_fd) || pwrite(_good, &done, sizeof done, 0) != sizeof done) return NO;
    }
    return YES;
}
@end
static NSString *digestOf(NSURL *file, void (^news)(unsigned long long done)) {
    int fd = open(file.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return nil;
    CC_SHA256_CTX x;
    CC_SHA256_Init(&x);
    NSMutableData *b = [NSMutableData dataWithLength:CHUNK];
    ssize_t n;
    unsigned long long done = 0;
    CFAbsoluteTime said = CFAbsoluteTimeGetCurrent();
    while ((n = read(fd, b.mutableBytes, CHUNK)) > 0) {
        CC_SHA256_Update(&x, b.bytes, (CC_LONG)n);
        done += (unsigned long long)n;
        if (CFAbsoluteTimeGetCurrent() - said > .15) { said = CFAbsoluteTimeGetCurrent(); news(done); }
    }
    close(fd);
    uint8_t h[32];
    CC_SHA256_Final(h, &x);
    NSMutableString *s = [NSMutableString string];
    for (int i = 0; i < 32; i++) [s appendFormat:@"%02x", h[i]];
    return n ? nil : s;
}

/* A Mac that wants the same covers: what it has, and what it was last told. */
@interface DaisyCovering : NSObject { @public nw_connection_t c; NSMutableDictionary<NSString *, NSNumber *> *its; NSDictionary *told; }
@end
@implementation DaisyCovering @end
enum { BIGGEST_COVER = 8 << 20 };

// ---------------------------------------------------------------- this device

@implementation DaisyNearby {
    dispatch_queue_t _q;                                    // everything below belongs to it
    nw_listener_t _pairs, _sends;
    nw_connection_t _asking, _sending;                      // one of each at a time
    NSString *_sender;
    BOOL _taking, _receives, _again;                        // the last: the Mac came back by itself
    NSMutableArray<nw_connection_t> *_watching;
    NSMutableArray<DaisyCovering *> *_covering;
    NSString *_run, *_runBefore;                            // of the app: which log an offset is in
    CFAbsoluteTime _said, _began, _stoppedAt;                /* _began: this file, from _from0 bytes on */
    unsigned long long _from0;
    NSString *_coming;                                      // the sum of the file that comes in, or did when it was held
    NSMutableDictionary<NSString *, NSNumber *> *_bad;      // pieces that were wrong, by the file's sum
    nw_browser_t _looks, _looksNew;
    NSDictionary<NSString *, NSDictionary *> *_here, *_strange;      // id -> to, name, covers, saves: paired ones, and those that can be
    NSMutableSet<NSString *> *_sharing;                     // that covers are shared with, or will be again
    dispatch_block_t _stopMeeting;                          // main queue
    dispatch_block_t _on;                                   // answers the Mac that waits while this is paused
}
+ (DaisyNearby *)shared {
    static DaisyNearby *one;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ one = [DaisyNearby new]; });
    return one;
}
- (instancetype)init {
    self = [super init];
    _q = DaisySync.shared.queue;                            // a connection can become one of its
    _name = @"This device";
    _model = @"";
    _watching = [NSMutableArray array];
    _covering = [NSMutableArray array];
    _bad = [NSMutableDictionary dictionary];
    _sharing = [NSMutableSet set];
    _here = _strange = @{};
    _nearby = @[];
    _strangers = @[];
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    _runBefore = [d stringForKey:@"DaisyLogRun"];
    _paused = [d boolForKey:@"DaisyNearbyPaused"];
    [d setObject:_run = NSUUID.UUID.UUIDString forKey:@"DaisyLogRun"];
    return self;
}
- (NSArray<NSDictionary *> *)macs {
    NSMutableArray *all = [NSMutableArray array];
    for (NSDictionary *m in knownMacs()) [all addObject:@{@"id": m[@"id"], @"name": m[@"name"] ?: @"Mac", @"model": m[@"model"] ?: @"Mac"}];
    return all;
}
- (void)tell:(void (^)(void))change {
    dispatch_async(dispatch_get_main_queue(), ^{ change(); [NSNotificationCenter.defaultCenter postNotificationName:DaisyNearbyChanged object:self]; });
}
- (void)forget:(NSString *)ident {
    keep(ident, nil);
    [DaisySync.shared forget:ident];
    dispatch_async(_q, ^{ if ([self->_sender isEqual:ident] && self->_sending) nw_connection_cancel(self->_sending); for (nw_connection_t c in self->_watching) nw_connection_cancel(c); });     // listen ends the rest
    [self listen];                                          // the listener has the keys it began with
    [self tell:^{}];
}

- (nw_listener_t)listenTo:(const char *)service keys:(NSArray<NSDictionary *> *)keys name:(NSString *)name took:(void (^)(nw_connection_t))took {
    nw_parameters_t p = parameters(keys, nil);
    here_only(p);
    nw_listener_t l;
#ifdef DAISY_NEARBY_TEST                                    // a device that is started again is where it was
    const char *port = keys ? getenv("DAISY_NEARBY_TEST_PORT") : NULL;
    nw_parameters_set_reuse_local_address(p, true);
    l = port ? nw_listener_create_with_port(port, p) : nw_listener_create(p);
#else
    l = nw_listener_create(p);
#endif
    if (!l) return nil;
    nw_advertise_descriptor_t ad = nw_advertise_descriptor_create_bonjour_service(name.UTF8String, service, NULL);
    nw_txt_record_t record = nw_txt_record_create_dictionary();
    NSString *ident = ownID();
    nw_txt_record_set_key(record, "id", (const uint8_t *)ident.UTF8String, strlen(ident.UTF8String));
    if (_covers) nw_txt_record_set_key(record, "covers", (const uint8_t *)"1", 1);
    if (_syncs) nw_txt_record_set_key(record, "saves", (const uint8_t *)"1", 1);
    nw_advertise_descriptor_set_txt_record_object(ad, record);
#ifndef DAISY_NEARBY_TEST                                   // the test connects to the port
    nw_listener_set_advertise_descriptor(l, ad);
#endif
    nw_listener_set_queue(l, _q);
    nw_listener_set_new_connection_limit(l, NW_LISTENER_INFINITE_CONNECTION_LIMIT);
    nw_listener_set_new_connection_handler(l, ^(nw_connection_t c) { took(c); });
    __weak typeof(self) weak = self;
    __weak nw_listener_t on = l;
    nw_listener_set_state_changed_handler(l, ^(nw_listener_state_t state, nw_error_t e) {
        if (state == nw_listener_state_ready) fprintf(stderr, "Transplant nearby: %s on port %d\n", service, nw_listener_get_port(on));
        if (state != nw_listener_state_failed && state != nw_listener_state_waiting) return;
        int code = e ? nw_error_get_error_code(e) : 0;
        fprintf(stderr, "Transplant nearby: %s stopped (%d)\n", service, code);
        [weak tell:^{ typeof(self) me = weak; if (me) me->_problem = @"This device cannot be found. Allow Local Network for Transplant in Settings > Privacy & Security, and turn Wi-Fi on."; }];
    });
    nw_listener_start(l);
    return l;
}
- (void)setPairing:(BOOL)on {
    _pairing = on;
    if (!on && _stopMeeting) _stopMeeting();
    if (on) _problem = nil;
    NSString *name = _name;
    dispatch_async(_q, ^{
        if (self->_pairs) nw_listener_cancel(self->_pairs);
        self->_pairs = nil;
        if (self->_looksNew) nw_browser_cancel(self->_looksNew);
        self->_looksNew = nil;
        self->_strange = @{};
        [self tell:^{ self->_strangers = @[]; }];
        if (!on) { if (self->_asking) nw_connection_cancel(self->_asking); return; }
        __weak typeof(self) weak = self;
        self->_pairs = [self listenTo:pairService keys:nil name:name took:^(nw_connection_t c) { [weak meet:c]; }];
        self->_looksNew = [self browse:pairService found:^(NSDictionary<NSString *, NSDictionary *> *all) {
            typeof(self) me = weak;
            if (!me) return;
            me->_strange = all.copy;
            NSMutableArray *new = [NSMutableArray array];
            for (NSString *i in all) if (![me known:i]) [new addObject:@{@"id": i, @"name": all[i][@"name"]}];
            [new sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [a[@"name"] localizedStandardCompare:b[@"name"]]; }];
            [me tell:^{ me->_strangers = new; }];
        }];
    });
}
- (void)setOpen:(BOOL)on { _open = on; [self listen]; if (!on) [DaisySync.shared leave]; }
- (NSString *)ident { return ownID(); }
- (void)setLogs:(BOOL)on { _logs = on; [self listen]; }
- (void)listen {
    BOOL on = _open, logs = _logs;
    NSArray *keys = on || logs ? knownMacs() : @[];
    NSString *name = _name;
    dispatch_async(_q, ^{
        if (self->_sends) nw_listener_cancel(self->_sends);
        self->_sends = nil;
        self->_receives = on;
        if (!on && self->_sending) nw_connection_cancel(self->_sending);
        if (!logs) for (nw_connection_t c in self->_watching) nw_connection_cancel(c);
        for (DaisyCovering *m in self->_covering) nw_connection_cancel(m->c);          // iOS may have ended it unseen. The other one comes back at once
        [self look:on && keys.count];
        __weak typeof(self) weak = self;
        if (keys.count) self->_sends = [self listenTo:sendService keys:keys name:name took:^(nw_connection_t c) { [weak receive:c]; }];
    });
}
- (void)start:(nw_connection_t)c over:(dispatch_block_t)over {
    nw_connection_set_queue(c, _q);
    [self when:c over:over];
    nw_connection_start(c);
}
- (void)when:(nw_connection_t)c over:(dispatch_block_t)over {
    nw_connection_set_state_changed_handler(c, ^(nw_connection_state_t state, nw_error_t e) {
        (void)e;
        if (state == nw_connection_state_failed) nw_connection_cancel(c);
        else if (state == nw_connection_state_cancelled) { nw_connection_set_state_changed_handler(c, NULL); over(); }
    });
}
- (void)after:(double)seconds do:(dispatch_block_t)what { dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), _q, what); }

// ---------------------------------------------------------------- pairing

- (void)meet:(nw_connection_t)c {
    __block BOOL answered = NO, began = NO, waits = NO;      // the last: the person here agreed, the one there has not
    [self start:c over:^{
        if (self->_asking == c) self->_asking = nil;
        if (began && !answered) dispatch_async(dispatch_get_main_queue(), ^{ if (self.withdrawn) self.withdrawn(); });
        if (waits) [self tell:^{ self->_problem = @"The other device did not finish pairing. Try again."; }];
        answered = YES;
    }];
    [self after:10 do:^{ if (!began) nw_connection_cancel(c); }];
    message(c, ^(NSDictionary *hello) {
        NSString *who = text(hello, @"name", 80), *ident = text(hello, @"id", 80);
        NSData *bound = bytes(hello, @"commit", 32);
        if (!who || !ident || !bound || ![hello[@"v"] isEqual:@1]) { sendLast(c, @{@"error": @"This device has another version of Transplant. Update both"}); return; }
        NSString *model = text(hello, @"model", 40);        // a Mac does not say
        if (self->_asking || self->_meeting) { sendLast(c, @{@"error": @"That device is being paired with another one"}); return; }
        self->_asking = c;
        began = YES;
        answered = YES;                                     // nothing is shown yet
        [self after:120 do:^{ if (self->_asking == c) nw_connection_cancel(c); }];
        SecKeyRef mine = SecKeyCreateRandomKey((__bridge CFDictionaryRef)curve(), NULL);
        SecKeyRef open = mine ? SecKeyCopyPublicKey(mine) : NULL;
        NSData *own = open ? CFBridgingRelease(SecKeyCopyExternalRepresentation(open, NULL)) : nil, *nonce = randomBytes(32);
        if (open) CFRelease(open);
        id key = CFBridgingRelease(mine);
        if (!own || !nonce) { nw_connection_cancel(c); return; }
        NSString *name = self->_name, *me = ownID();
        sendMessage(c, @{@"name": name, @"id": me, @"model": self->_model, @"key": base64(own), @"nonce": base64(nonce)}, nil);
        message(c, ^(NSDictionary *half) {
            NSData *theirs = bytes(half, @"key", 65), *n = bytes(half, @"nonce", 32);
            NSData *secret = theirs && n && same(sha(@[theirs, n]), bound) ? agree((__bridge SecKeyRef)key, theirs) : nil;
            if (!secret) { nw_connection_cancel(c); return; }
            NSData *all = sha(@[utf(@"transplant pairing 1"), utf(ident), utf(who), theirs, n, utf(me), utf(name), own, nonce]);
            NSData *root = mac(all, secret), *digits = mac(root, utf(@"number"));
            uint64_t d;
            [digits getBytes:&d length:8];
            NSString *number = [NSString stringWithFormat:@"%06llu", CFSwapInt64BigToHost(d) % 1000000];
            __block BOOL here = NO, there = NO;
            dispatch_block_t both = ^{
                if (!here || !there) return;
                waits = NO;
                if (self->_asking == c) self->_asking = nil;      // another can be next
                BOOL ok = keep(ident, [NSPropertyListSerialization dataWithPropertyList:@{@"id": ident, @"name": who, @"model": model ?: @"Mac", @"key": mac(root, utf(@"key"))} format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil]);
                if (ok) fprintf(stderr, "Transplant nearby: paired with %s\n", model ? "another device" : "a Mac");
                [self tell:^{ if (!ok) self->_problem = @"The pairing could not be saved on this device. Forget it on the other one and try again."; [self listen]; }];       // with the new key
                [self after:1 do:^{ nw_connection_cancel(c); }];
            };
            answered = NO;
            message(c, ^(NSDictionary *yes) {
                if (!same(bytes(yes, @"ok", 32), mac(root, utf(@"mac")))) { nw_connection_cancel(c); return; }
                there = YES;
                both();
            });
            dispatch_async(dispatch_get_main_queue(), ^{
                __block BOOL once = NO;
                void (^answer)(BOOL) = ^(BOOL match) {
                    if (once) return;
                    once = YES;
                    dispatch_async(self->_q, ^{
                        if (self->_asking != c) return;     // too late
                        answered = YES;
                        if (!match) { sendLast(c, @{@"error": @"Pairing was canceled on the other device"}); return; }
                        here = waits = YES;
                        sendMessage(c, @{@"ok": base64(mac(root, utf(@"device")))}, both);
                    });
                };
                if (self.ask) self.ask(who, number, answer); else answer(NO);
            });
        });
    });
}

// ---------------------------------------------------------------- the log, read from the Mac

static NSString *ownBuild(void) { return [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"0"; }
- (void)watch:(nw_connection_t)c hello:(NSDictionary *)hello {
    NSString *run = text(hello, @"run", 80);
    unsigned long long from = [hello[@"from"] isKindOfClass:NSNumber.class] && [hello[@"from"] longLongValue] > 0 ? [hello[@"from"] unsignedLongLongValue] : 0;
    dispatch_async(dispatch_get_main_queue(), ^{
        BOOL may = self.logs;
        NSURL *folder = self.logFolder;
        NSDictionary *me = @{@"v": @1, @"name": self.name, @"model": self.model, @"build": ownBuild(), @"log": @(may && folder), @"run": self->_run};
        dispatch_async(self->_q, ^{
            if (!may || !folder || self->_watching.count > 3) { sendLast(c, me); return; }
            [self->_watching addObject:c];
            [self when:c over:^{ [self->_watching removeObject:c]; [self tell:^{ self->_watched = self->_watching.count > 0; }]; }];
            [self tell:^{ self->_watched = YES; }];
            BOOL same = [run isEqual:self->_run], before = run && [run isEqual:self->_runBefore];
            sendMessage(c, me, nil);
            NSURL *now = [folder URLByAppendingPathComponent:@"Current.log"];
            struct stat st;
            unsigned long long size = !stat(now.fileSystemRepresentation, &st) ? (unsigned long long)st.st_size : 0, last = 2 << 20;
            dispatch_block_t current = ^{ [self feed:c file:now run:self->_run from:same ? MIN(from, size) : size > last ? size - last : 0 then:nil]; };
            if (before) [self feed:c file:[folder URLByAppendingPathComponent:@"Previous.log"] run:run from:from then:current]; else current();
        });
    });
}
/* What the file has from `at` on. With `then` that is all, and it is over; without, more comes as it is written. */
- (void)feed:(nw_connection_t)c file:(NSURL *)file run:(NSString *)run from:(unsigned long long)at then:(dispatch_block_t)then {
    if (![_watching containsObject:c]) return;
    NSMutableData *d = [NSMutableData dataWithLength:128 << 10];
    int fd = open(file.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    ssize_t n = fd >= 0 ? pread(fd, d.mutableBytes, d.length, (off_t)at) : -1;
    if (fd >= 0) close(fd);
    if (n <= 0) {
        if (then) then(); else [self after:.25 do:^{ [self feed:c file:file run:run from:at then:nil]; }];
        return;
    }
    d.length = (NSUInteger)n;
    sendMessage(c, @{@"run": run, @"at": @(at), @"bytes": base64(d)}, ^{ [self feed:c file:file run:run from:at + (unsigned long long)n then:then]; });
}

// ---------------------------------------------------------------- covers

- (void)coversChanged { dispatch_async(_q, ^{ for (DaisyCovering *m in self->_covering) [self cover:m]; }); }
/* Says what is here if that changed, and sends each cover that is later than the Mac's. */
- (void)cover:(DaisyCovering *)m {
    NSDictionary *mine = _covers(), *say = _names ? @{@"op": @"covers", @"games": mine, @"names": _names()} : @{@"op": @"covers", @"games": mine};
    if (![say isEqual:m->told]) { m->told = say; sendMessage(m->c, say, nil); }
    for (NSString *game in m->its.allKeys) {
        long long at = [mine[game] longLongValue];
        if (llabs(at) <= llabs(m->its[game].longLongValue)) continue;
        NSData *d = at > 0 ? _cover(game) : nil;
        if (at > 0 && (!d.length || d.length > BIGGEST_COVER)) continue;
        m->its[game] = @(at);
        sendMessage(m->c, @{@"op": @"cover", @"game": game, @"at": @(at), @"size": @(d.length)}, nil);
        if (d) nw_connection_send(m->c, dispatch_data_create(d.bytes, d.length, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT), NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, true, ^(nw_error_t e) { (void)e; });
    }
}
- (void)keepCovers:(nw_connection_t)c come:(BOOL)come {      // come: the other one connected
    if (!_receives || !_covers || _covering.count > 3) { sendLast(c, @{@"error": @"The library is not open there", @"later": @YES}); return; }
    DaisyCovering *m = [DaisyCovering new];
    m->c = c;
    m->its = [NSMutableDictionary dictionary];
    [_covering addObject:m];
    [self when:c over:^{ [self->_covering removeObject:m]; }];
    if (come) sendMessage(c, @{@"v": @1}, nil);
    [self cover:m];
    [self covers:m];
}
- (void)covers:(DaisyCovering *)m {
    message(m->c, ^(NSDictionary *d) {
        NSDictionary *games = [d[@"games"] isKindOfClass:NSDictionary.class] ? d[@"games"] : nil;
        if ([d[@"op"] isEqual:@"covers"] && games) {
            [m->its removeAllObjects];
            for (NSString *game in games) if ([games[game] isKindOfClass:NSNumber.class]) m->its[game] = games[game];
            NSDictionary *names = [d[@"names"] isKindOfClass:NSDictionary.class] ? d[@"names"] : nil;
            BOOL took = NO;
            for (NSString *game in self->_takeName ? names : nil) {
                NSDictionary *n = [names[game] isKindOfClass:NSDictionary.class] ? names[game] : nil;
                if (![n[@"name"] isKindOfClass:NSString.class] || ![n[@"at"] isKindOfClass:NSNumber.class] || [n[@"name"] length] > 200) continue;
                if (self->_takeName(game, n[@"name"], [n[@"at"] longLongValue])) took = YES;
            }
            if (took) for (DaisyCovering *other in self->_covering) if (other != m) [self cover:other];      // another Mac wants it too
            [self cover:m];
            [self covers:m];
            return;
        }
        NSString *game = text(d, @"game", 100);
        NSNumber *at = [d[@"at"] isKindOfClass:NSNumber.class] ? d[@"at"] : nil, *size = [d[@"size"] isKindOfClass:NSNumber.class] ? d[@"size"] : nil;
        long long n = size.longLongValue;
        if (![d[@"op"] isEqual:@"cover"] || !game || !at.longLongValue || !size || n < 0 || n > BIGGEST_COVER || (at.longLongValue > 0) != (n > 0)) { nw_connection_cancel(m->c); return; }
        void (^took)(NSData *) = ^(NSData *picture) {
            m->its[game] = at;
            if (self->_takeCover(game, picture, at.longLongValue)) for (DaisyCovering *other in self->_covering) [self cover:other];      // another Mac wants it too
            [self covers:m];
        };
        if (!n) { took(nil); return; }
        nw_connection_receive(m->c, (uint32_t)n, (uint32_t)n, ^(dispatch_data_t b, nw_content_context_t x, bool end, nw_error_t e) {
            (void)x; (void)end;
            if (e || !b || dispatch_data_get_size(b) != (size_t)n) { nw_connection_cancel(m->c); return; }
            took(flat(b));
        });
    });
}

// ---------------------------------------------------------------- other devices

/* The one with the lower ID connects, for covers and for saves, so the two do not both do it. A Mac always does. */
- (void)look:(BOOL)on {                                     // on _q
#ifdef DAISY_NEARBY_TEST
    return;                                                 // pretend: says who is there
#endif
    if (_looks) nw_browser_cancel(_looks);
    _looks = nil;
    _here = @{};
    if (on) _looks = [self browse:sendService found:^(NSDictionary *all) { [self found:all]; }];
    if (!on) [self found:@{}];
}
- (nw_browser_t)browse:(const char *)service found:(void (^)(NSDictionary<NSString *, NSDictionary *> *))found {
    nw_parameters_t p = nw_parameters_create();
    nw_parameters_set_include_peer_to_peer(p, true);
    nw_browse_descriptor_t d = nw_browse_descriptor_create_bonjour_service(service, NULL);
    nw_browse_descriptor_set_include_txt_record(d, true);
    nw_browser_t b = nw_browser_create(d, p);
    nw_browser_set_queue(b, _q);
    NSMutableDictionary<NSString *, NSDictionary *> *all = [NSMutableDictionary dictionary];
    NSString *(^txt)(nw_browse_result_t, const char *) = ^NSString *(nw_browse_result_t r, const char *key) {
        nw_txt_record_t t = nw_browse_result_copy_txt_record_object(r);
        __block NSString *s = nil;
        if (t) nw_txt_record_access_key(t, key, ^bool(const char *k, nw_txt_record_find_key_t f, const uint8_t *v, size_t n) { (void)k; if (f == nw_txt_record_find_key_non_empty_value) s = [[NSString alloc] initWithBytes:v length:MIN(n, (size_t)80) encoding:NSUTF8StringEncoding]; return true; });
        return s;
    };
    nw_browser_set_browse_results_changed_handler(b, ^(nw_browse_result_t old, nw_browse_result_t now, bool complete) {
        nw_browse_result_change_t c = nw_browse_result_get_changes(old, now);
        NSString *was = old ? txt(old, "id") : nil, *ident = now ? txt(now, "id") : nil;
        if (was && (c & nw_browse_result_change_result_removed || ![was isEqual:ident])) [all removeObjectForKey:was];
        if (ident && !(c & nw_browse_result_change_result_removed) && ![ident isEqual:ownID()]) {
            nw_endpoint_t e = nw_browse_result_copy_endpoint(now);
            all[ident] = @{@"to": e, @"name": @(nw_endpoint_get_bonjour_service_name(e) ?: ""), @"covers": @(txt(now, "covers") != nil), @"saves": @(txt(now, "saves") != nil)};
        }
        if (complete) found(all);
    });
    nw_browser_start(b);
    return b;
}
- (void)found:(NSDictionary<NSString *, NSDictionary *> *)all {
    NSMutableDictionary *here = [NSMutableDictionary dictionary], *mine = [NSMutableDictionary dictionary];
    for (NSDictionary *k in knownMacs()) {
        NSDictionary *f = all[k[@"id"]];
        if (!f) continue;
        here[k[@"id"]] = f;
        if ([ownID() compare:k[@"id"]] != NSOrderedAscending) continue;
        if ([f[@"saves"] boolValue] && _syncs) mine[k[@"id"]] = @{@"to": f[@"to"], @"key": k[@"key"], @"name": k[@"name"] ?: @""};
        if ([f[@"covers"] boolValue] && _covers) [self shareCovers:k];
    }
    _here = here;
    [DaisySync.shared near:mine];
    NSArray *ids = here.allKeys;
    [self tell:^{ self->_nearby = ids; }];
}
- (void)shareCovers:(NSDictionary *)k {
    NSString *ident = k[@"id"];
    if ([_sharing containsObject:ident]) return;
    [_sharing addObject:ident];
    __block BOOL in = NO;
    dispatch_block_t again = ^{ [self after:2 do:^{ [self->_sharing removeObject:ident]; if (self->_here[ident]) [self shareCovers:k]; }]; };
    nw_endpoint_t to = _here[ident][@"to"];
    if (!to) { again(); return; }
    nw_connection_t c = nw_connection_create(to, parameters(@[k], ownID()));
    nw_connection_set_queue(c, _q);
    nw_connection_set_state_changed_handler(c, ^(nw_connection_state_t s, nw_error_t e) {
        (void)e;
        if (s == nw_connection_state_failed || s == nw_connection_state_waiting) nw_connection_cancel(c);
        else if (s == nw_connection_state_cancelled) { nw_connection_set_state_changed_handler(c, NULL); again(); }
        else if (s == nw_connection_state_ready) {
            sendMessage(c, @{@"v": @1, @"id": ownID(), @"name": self->_name, @"for": @"covers"}, nil);
            message(c, ^(NSDictionary *m) {
                if (![m[@"v"] isEqual:@1]) { nw_connection_cancel(c); return; }
                in = YES;
                [self keepCovers:c come:NO];
                __weak nw_connection_t weak = c;
                dispatch_block_t gone = ^{ for (DaisyCovering *o in self->_covering.copy) if (o->c == weak) [self->_covering removeObject:o]; again(); };
                [self when:c over:gone];
            });
        }
    });
    [self after:20 do:^{ if (!in) nw_connection_cancel(c); }];
    nw_connection_start(c);
}
- (NSDictionary *)known:(NSString *)ident { for (NSDictionary *k in knownMacs()) if ([k[@"id"] isEqual:ident]) return k; return nil; }
- (void)pairWith:(NSString *)ident {                        // main queue
    if (_meeting) return;
    _meeting = YES;
    _problem = nil;
    NSString *name = _name, *model = _model;
    dispatch_async(_q, ^{
        nw_endpoint_t to = self->_strange[ident][@"to"];
        if (!to || self->_asking) { [self tell:^{ self->_meeting = NO; self->_problem = @"That device is no longer there. Keep Your Devices open on both."; }]; return; }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSString *why = nil;
            NSDictionary *d = daisy_pair(to, ownID(), name, model, ^BOOL(NSString *other, NSString *number) {
                dispatch_semaphore_t s = dispatch_semaphore_create(0);
                __block BOOL match = NO;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (!self.ask) { dispatch_semaphore_signal(s); return; }
                    __block BOOL once = NO;
                    self.ask(other, number, ^(BOOL yes) { if (once) return; once = YES; match = yes; dispatch_semaphore_signal(s); });
                });
                if (dispatch_semaphore_wait(s, dispatch_time(DISPATCH_TIME_NOW, 115 * NSEC_PER_SEC))) dispatch_async(dispatch_get_main_queue(), ^{ if (self.withdrawn) self.withdrawn(); });
                return match;
            }, ^{}, ^(dispatch_block_t stop) { dispatch_async(dispatch_get_main_queue(), ^{ self->_stopMeeting = stop; }); }, &why);
            BOOL ok = d && keep(d[@"id"], [NSPropertyListSerialization dataWithPropertyList:d format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil]);
            if (d && !ok) why = @"The pairing could not be saved on this device. Forget it on the other one and try again.";
            if (ok) fprintf(stderr, "Transplant nearby: paired with another device\n");
            [self tell:^{ self->_meeting = NO; self->_stopMeeting = nil; self->_problem = ok || !why.length ? nil : why; [self listen]; }];
        });
    });
}
- (void)send:(NSArray<DaisyParcel *> *)parcels title:(NSString *)title to:(NSString *)ident {
    NSDictionary *k = [self known:ident];
    if (!k || (_out && !_out.over)) return;
    dispatch_queue_t q = _q;
    _out = [[DaisySending alloc] initWith:parcels title:title to:k as:ownID() called:_name at:^nw_endpoint_t {
        __block nw_endpoint_t to = nil;
        dispatch_sync(q, ^{ to = self->_here[ident][@"to"]; });
        return to;
    } changed:^{ [NSNotificationCenter.defaultCenter postNotificationName:DaisyNearbyChanged object:self]; }];
    [self tell:^{}];
}
- (void)clearOut { if (_out.over) _out = nil; [self tell:^{}]; }
#ifdef DAISY_NEARBY_TEST
- (void)pretend:(NSString *)ident port:(NSString *)port to:(BOOL)pair {      // what Bonjour would have found
    dispatch_async(_q, ^{
        NSDictionary *all = @{ident: @{@"to": nw_endpoint_create_host("127.0.0.1", port.UTF8String), @"name": @"Found", @"covers": @YES, @"saves": @YES}};
        if (pair) { self->_strange = all; dispatch_async(dispatch_get_main_queue(), ^{ [self pairWith:ident]; }); } else [self found:all];
    });
}
#endif
- (void)clear { _item = nil; _last = nil; _problem = nil; _held = nil; [self tell:^{}]; }
- (void)setPaused:(BOOL)on { _paused = on; [NSUserDefaults.standardUserDefaults setBool:on forKey:@"DaisyNearbyPaused"]; }
- (NSString *)waits:(NSString *)mac { return _paused ? @"Paused" : [NSString stringWithFormat:@"Waiting for %@", mac.length ? mac : @"the other device"]; }
/* The Mac takes the closed connection for a lost one, comes back, and is told. */
- (void)pause {
    if (!_item || (_what && ![_step isEqual:@"Receiving"])) return;
    [self setPaused:YES];
    dispatch_async(_q, ^{ if (self->_sending && !self->_taking) nw_connection_cancel(self->_sending); [self tell:^{ if (self->_item) self->_held = [self waits:self->_from]; }]; });
}
- (void)resume {
    [self setPaused:NO];
    dispatch_async(_q, ^{
        dispatch_block_t on = self->_on;
        self->_on = nil;
        [self tell:^{ if (self->_held) self->_held = [self waits:self->_from]; }];
        if (on) on();
    });
}
- (void)stop {
    [self setPaused:NO];
    dispatch_async(_q, ^{
        if (self->_taking) return;
        if (self->_coming) sleeps(self->_coming, YES);
        self->_coming = nil;
        self->_on = nil;
        self->_stoppedAt = CFAbsoluteTimeGetCurrent();
        if (self->_sending) nw_connection_cancel(self->_sending);
        [self tell:^{ self->_what = self->_step = self->_problem = self->_held = nil; self->_item = nil; }];
    });
}
- (void)discard {
    NSString *sum = _item[@"sha256"];
    [self stop];
    dispatch_async(_q, ^{ if (sum && !self->_taking) dropped(sum); });
}
- (void)recall {
    dispatch_async(_q, ^{
        if (self->_sending || self->_taking) return;
        sweep(incoming(), nil);
        NSDictionary *last = nil;
        NSDate *when = nil;
        for (NSURL *u in [NSFileManager.defaultManager contentsOfDirectoryAtURL:incoming() includingPropertiesForKeys:nil options:0 error:nil]) {
            if (![u.pathExtension isEqual:@"plist"]) continue;
            NSDictionary *d = [NSDictionary dictionaryWithContentsOfURL:u error:nil];
            NSString *sum = u.lastPathComponent.stringByDeletingPathExtension;
            if (sum.length != 64) continue;
            NSDate *at = [NSFileManager.defaultManager attributesOfItemAtPath:hereOf(sum, @"part").path error:nil].fileModificationDate;
            if (![d[@"what"] isKindOfClass:NSDictionary.class] || !at) { dropped(sum); continue; }
            if (![d[@"asleep"] boolValue] && (!when || [at compare:when] == NSOrderedDescending)) { last = d; when = at; }
        }
        if (!last) { [self tell:^{ [self setPaused:NO]; }]; return; }
        NSDictionary *what = last[@"what"];
        uint64_t good = 0;
        [[NSData dataWithContentsOfURL:hereOf(what[@"sha256"], @"good")] getBytes:&good length:sizeof good];
        unsigned long long size = [what[@"size"] unsignedLongLongValue], done = MIN(good * [last[@"piece"] unsignedLongLongValue], size);
        self->_coming = what[@"sha256"];
        [self tell:^{ if (self->_what || self->_item) return; self->_from = last[@"from"]; self->_item = what; self->_done = done; self->_total = size; self->_held = [self waits:self->_from]; }];
    });
}
- (void)tellAbout:(nw_connection_t)c {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableDictionary *me = [@{@"v": @1, @"name": self.name, @"build": ownBuild()} mutableCopy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *v = [incoming() resourceValuesForKeys:@[NSURLVolumeAvailableCapacityForImportantUsageKey, NSURLVolumeTotalCapacityKey] error:nil];
            if (v[NSURLVolumeAvailableCapacityForImportantUsageKey]) me[@"free"] = v[NSURLVolumeAvailableCapacityForImportantUsageKey];
            if (v[NSURLVolumeTotalCapacityKey]) me[@"size"] = v[NSURLVolumeTotalCapacityKey];
            NSMutableDictionary *parts = [NSMutableDictionary dictionary];      // what is here of files that did not come in whole
            for (NSURL *u in [NSFileManager.defaultManager contentsOfDirectoryAtURL:incoming() includingPropertiesForKeys:nil options:0 error:nil]) {
                struct stat st;
                if ([u.pathExtension isEqual:@"part"] && !stat(u.fileSystemRepresentation, &st)) parts[u.lastPathComponent.stringByDeletingPathExtension] = @((unsigned long long)st.st_size);
            }
            me[@"parts"] = parts;
            if (self.stock) [me addEntriesFromDictionary:self.stock()];
            sendLast(c, me);
        });
    });
}
- (void)receive:(nw_connection_t)c {
    [self start:c over:^{
        if (self->_sending != c) return;
        self->_sending = nil;
        self->_sender = nil;
        self->_on = nil;
        if (!self->_taking) [self tell:^{
            if (self->_what) self->_held = [self waits:self->_from];         // the Mac comes back by itself
            self->_what = self->_step = nil;
        }];
    }];
    message(c, ^(NSDictionary *hello) {
        NSString *who = text(hello, @"name", 80), *ident = text(hello, @"id", 80);
        if (!who || !ident || ![hello[@"v"] isEqual:@1]) { sendLast(c, @{@"error": @"This device has another version of Transplant. Update both"}); return; }
        if ([hello[@"for"] isEqual:@"watch"]) { [self watch:c hello:hello]; return; }
        if ([hello[@"for"] isEqual:@"about"]) { [self tellAbout:c]; return; }
        if ([hello[@"for"] isEqual:@"covers"]) { [self keepCovers:c come:YES]; return; }
        if ([hello[@"for"] isEqual:@"saves"]) {
            if (!self->_receives || !self->_syncs) sendLast(c, @{@"error": @"The library is not open there", @"later": @YES});
            else [DaisySync.shared joined:c peer:ident called:who];
            return;
        }
        if (!self->_receives) { sendLast(c, @{@"error": @"A game is being played there. It goes on when the library is open again", @"later": @YES}); return; }
        if (self->_taking || (self->_sending && ![self->_sender isEqual:ident])) { sendLast(c, @{@"error": @"This device is busy with another file. It goes on after that", @"later": @YES}); return; }
        /* The Mac takes a lost connection for bad luck and comes back. This time it was the person here. */
        BOOL again = [hello[@"again"] isKindOfClass:NSNumber.class] ? [hello[@"again"] boolValue] : YES, was = CFAbsoluteTimeGetCurrent() - self->_stoppedAt < 15;
        self->_stoppedAt = 0;
        BOOL fresh = [hello[@"new"] isEqual:@YES];         // the person there pressed Send, or tells something
        if (was && again) { sendLast(c, @{@"error": @"It was stopped on the device. Send it again, and it goes on where it stopped"}); return; }
        nw_connection_t old = self->_sending;
        self->_sending = c;                                 // the same Mac again: its old connection is lost
        self->_sender = ident;
        self->_again = again;
        if (old) nw_connection_cancel(old);
        dispatch_async(dispatch_get_main_queue(), ^{
            NSMutableDictionary *me = [@{@"v": @1, @"name": self.name, @"model": self.model, @"takes": @[@"game", @"files", @"app"], @"build": ownBuild(), @"pieces": @1} mutableCopy];
            if (self.about) [me addEntriesFromDictionary:self.about()];
            BOOL waits = self->_paused && self->_item && !fresh && [hello[@"pieces"] isEqual:@1];
            if (self->_paused && !waits) [self setPaused:NO];               // a new one, sent on purpose
            dispatch_async(self->_q, ^{
                if (self->_sending != c) return;
                dispatch_block_t go = ^{ if (self->_sending != c) return; sendMessage(c, me, nil); [self next:c]; };
                if (!waits) { go(); return; }
                self->_on = go;
                sendMessage(c, @{@"paused": @YES}, nil);
            });
        });
    });
}
- (void)next:(nw_connection_t)c {
    message(c, ^(NSDictionary *m) {
        BOOL halts = [m[@"op"] isEqual:@"pause"];
        if (halts || [m[@"op"] isEqual:@"stop"]) {
            if (!halts && self->_coming) sleeps(self->_coming, YES);
            [self tell:^{ self->_what = self->_step = nil; if (!halts) self->_item = nil; self->_held = halts && self->_item ? [@"Paused on " stringByAppendingString:self->_from ?: @"the other device"] : nil; }];
            sendLast(c, @{@"ok": @YES});
            return;
        }
        if (!m || ![m[@"op"] isEqual:@"put"]) { nw_connection_cancel(c); return; }
        NSString *name = text(m, @"name", 200), *kind = text(m, @"kind", 10), *sum = text(m, @"sha256", 64), *game = text(m, @"game", 100), *abi = text(m, @"abi", 40), *title = text(m, @"title", 200);
        unsigned long long size = [m[@"size"] isKindOfClass:NSNumber.class] && [m[@"size"] longLongValue] > 0 ? [m[@"size"] unsignedLongLongValue] : 0;
        NSCharacterSet *hex = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"];
        if (!name || [name hasPrefix:@"."] || ![name isEqual:name.lastPathComponent] || !size || sum.length != 64 || [sum rangeOfCharacterFromSet:hex.invertedSet].length || !game ||
            ![name.pathExtension.lowercaseString isEqual:@{@"game": @"transplant", @"files": @"zip", @"app": @"ipa"}[kind ?: @""]]) { nw_connection_cancel(c); return; }
        /* The sums of its pieces, which must be as many as the size says. */
        unsigned long long piece = [m[@"piece"] isKindOfClass:NSNumber.class] && [m[@"piece"] longLongValue] > 0 ? [m[@"piece"] unsignedLongLongValue] : 0;
        NSData *sums = piece >= 1 << 20 && piece <= 1ull << 32 && size <= 1ull << 50 ? bytes(m, @"pieces", (NSUInteger)((size + piece - 1) / piece) * 32) : nil;
        if (m[@"pieces"] && !sums) { nw_connection_cancel(c); return; }
        NSMutableDictionary *what = [@{@"kind": kind, @"name": name, @"size": @(size), @"sha256": sum, @"game": game} mutableCopy];
        if (abi) what[@"abi"] = abi;
        if (title.length) what[@"title"] = title;
        int part = [m[@"part"] isKindOfClass:NSNumber.class] ? [m[@"part"] intValue] : 1, of = [m[@"of"] isKindOfClass:NSNumber.class] ? [m[@"of"] intValue] : 1;
        if (part >= 1 && part <= of && of < 100) { what[@"part"] = @(part); what[@"of"] = @(of); }
        BOOL more = part < of;                              // another one follows: it is not over between the two
        void (^no)(NSString *) = ^(NSString *why) {
            [self tell:^{ self->_problem = why; self->_what = self->_step = self->_held = nil; self->_item = what; }];
            sendMessage(c, @{@"error": why}, nil);
            [self next:c];
        };
        NSString *why = self.refuse ? self.refuse(what) : nil;
        if (why) { no(why); return; }
        if (self.already && self.already(what)) {
            dropped(sum);
            [self tell:^{ self->_last = name; self->_problem = self->_held = nil; self->_item = what; self->_what = more ? name : nil; self->_step = more ? @"Next file" : nil; }];
            sendMessage(c, @{@"same": @YES}, nil);
            [self next:c];
            return;
        }
        if (self->_again && [[NSDictionary dictionaryWithContentsOfURL:hereOf(sum, @"plist") error:nil][@"asleep"] boolValue]) {
            sendLast(c, @{@"error": @"It was stopped on the device. Send it again, and it goes on where it stopped"});
            return;
        }
        if ([self->_bad[sum] intValue] > 1) { self->_bad[sum] = nil; no(@"The file changed on the other device while it was sent. Send it again."); return; }
        sweep(incoming(), sum);
        NSString *mac = nil;
        for (NSDictionary *d in knownMacs()) if ([d[@"id"] isEqual:self->_sender]) mac = d[@"name"];
        NSURL *file = hereOf(sum, @"part");
        /* From a whole file on. It is kept until it is taken in, so an error, or a crash, does not cost it. */
        void (^whole)(NSURL *, BOOL) = ^(NSURL *u, BOOL checked) {
            [self tell:^{ self->_what = name; self->_step = checked ? nil : @"Checking"; self->_item = what; self->_total = size; self->_done = 0; self->_left = 0; self->_held = self->_problem = nil; }];
            NSString *wrong = nil;
            if (!checked && ![digestOf(u, ^(unsigned long long n) { [self tell:^{ self->_done = n; }]; }) isEqual:sum]) { wrong = @"The file was damaged on the way. Send it again."; dropped(sum); }
            else {
                NSString *step = [kind isEqual:@"game"] ? @"Adding to your library" : [kind isEqual:@"app"] ? @"Saving" : @"Preparing the game files";
                [self tell:^{ self->_step = step; self->_done = 0; self->_total = 0; }];
                __block CFAbsoluteTime said = 0;
                NSError *e = nil;
                @try {
                    e = self.take ? self.take(what, u, ^(unsigned long long done, unsigned long long total) {
                        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
                        if (now - said < .2) return;
                        said = now;
                        [self tell:^{ self->_done = done; self->_total = total; }];
                    }) : nil;
                } @catch (NSException *x) {                 // it would end the app, and nobody would know why
                    fprintf(stderr, "Transplant nearby: %s was not taken in: %s: %s\n", name.UTF8String, x.name.UTF8String, x.reason.UTF8String);
                    wrong = [NSString stringWithFormat:@"%@ is here, but it could not be added (%@). Send it again, and it is tried again without sending it all.", name, x.name];
                }
                if (e) wrong = e.localizedDescription ?: @"It could not be added.";
            }
            dispatch_async(self->_q, ^{
                self->_taking = NO;
                if (wrong) { no(wrong); return; }
                dropped(sum);
                [self->_bad removeObjectForKey:sum];
                self->_coming = nil;
                [self tell:^{ self->_last = name; self->_what = more ? name : nil; self->_step = more ? @"Next file" : nil; self->_problem = nil; }];
                sendMessage(c, @{@"ok": @YES}, nil);
                [self next:c];
            });
        };
        dispatch_block_t receive = ^{
            struct stat st;
            NSNumber *room = nil;
            [incoming() getResourceValue:&room forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
            unsigned long long here = !stat(file.fileSystemRepresentation, &st) ? MIN((unsigned long long)st.st_size, size) : 0;
            unsigned long long all = [m[@"room"] isKindOfClass:NSNumber.class] && [m[@"room"] longLongValue] > 0 ? MAX(size, [m[@"room"] unsignedLongLongValue]) : size;
            if (room && room.unsignedLongLongValue < all - here + (200ull << 20)) {
                no([NSString stringWithFormat:@"There is not enough room for %@. It needs %@ and %@ is free.", name,
                    [NSByteCountFormatter stringFromByteCount:(long long)(all - here) countStyle:NSByteCountFormatterCountStyleFile], [NSByteCountFormatter stringFromByteCount:room.longLongValue countStyle:NSByteCountFormatterCountStyleFile]]);
                return;
            }
            DaisyPart *part = [[DaisyPart alloc] initWith:what from:mac piece:piece sums:sums];
            if (!part) { no(@"The file could not be written on this device."); return; }
            unsigned long long have = part.have;
            self->_coming = sum;
            [self tell:^{ self->_from = mac; self->_what = name; self->_step = @"Receiving"; self->_done = have; self->_total = size; self->_problem = self->_held = nil; self->_item = what; self->_left = 0; }];
            self->_began = CFAbsoluteTimeGetCurrent();
            self->_from0 = have;
            sendMessage(c, @{@"have": @(have)}, nil);
            [self fill:part of:size on:c then:^(BOOL ok) {
                [part close];
                if (part.bad) self->_bad[sum] = @([self->_bad[sum] intValue] + 1);
                if (!ok) { nw_connection_cancel(c); return; }
                self->_taking = YES;
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ whole(file, sums != nil); });
            }];
        };
        NSArray<NSURL *> *maybe = self.find ? self.find(what) : nil;
        if (!maybe.count) { receive(); return; }
        self->_taking = YES;                                // reading them takes a while
        [self tell:^{ self->_from = mac; self->_what = name; self->_step = @"Checking a copy that is here"; self->_done = 0; self->_total = size; self->_item = what; self->_held = self->_problem = nil; }];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            for (NSURL *u in maybe) {
                if (![digestOf(u, ^(unsigned long long n) { [self tell:^{ self->_done = n; }]; }) isEqual:sum]) continue;
                fprintf(stderr, "Transplant nearby: %s is here already and was not sent again\n", name.UTF8String);
                whole(u, YES);
                return;
            }
            dispatch_async(self->_q, ^{ self->_taking = NO; if (self->_sending == c) receive(); });
        });
    });
}
- (void)fill:(DaisyPart *)part of:(unsigned long long)size on:(nw_connection_t)c then:(void (^)(BOOL))then {
    if (part.have == size) { then(YES); return; }
    nw_connection_receive(c, 1, (uint32_t)MIN(size - part.have, (unsigned long long)CHUNK), ^(dispatch_data_t d, nw_content_context_t x, bool end, nw_error_t e) {
        (void)x; (void)end;
        @autoreleasepool {                                  // the queue empties its own only when nothing comes
            __block BOOL ok = d != nil;
            if (d) dispatch_data_apply(d, ^bool(dispatch_data_t r, size_t from, const void *p, size_t len) { (void)r; (void)from; return ok = [part write:p length:len]; });
            if (!ok || (e && part.have < size)) { then(NO); return; }
            CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
            if (now - self->_said > .15) {
                self->_said = now;
                unsigned long long at = part.have;
                double took = now - self->_began, rate = took > 2 ? (double)(at - self->_from0) / took : 0;
                [self tell:^{ if (!self->_what) return; self->_done = at; self->_left = rate > 0 ? (double)(size - at) / rate : 0; }];
            }
        }
        [self fill:part of:size on:c then:then];
    });
}
@end
