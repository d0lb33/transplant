#import "SyncLink.h"
#import "NearbyWire.h"
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

NSNotificationName const DaisySyncChanged = @"DaisySyncChanged";
enum { LONGEST_LINE = 1000 };
static NSFileManager *fm(void) { return NSFileManager.defaultManager; }

@implementation DaisySyncGame @end
@implementation DaisySyncStatus @end

/* A connection to another device. */
@interface DaisyLink : NSObject { @public
    nw_connection_t c;
    NSString *peer, *name;
    NSDictionary *its, *told;                               // its state, and what it was told of this one's
    NSMutableDictionary<NSString *, NSDictionary *> *sent;  // heads it was given and did not take, so they are not sent over and over
    NSMutableDictionary<NSString *, NSString *> *refused;
    NSString *sending;                                      // the game whose saves go out: nothing else can until they are out
    NSMutableArray<NSDictionary *> *held;                   // answers that wait until those are out
    BOOL dialed;
}
@end
@implementation DaisyLink @end

@implementation DaisySync {
    dispatch_queue_t _q, _work;                             // _q: all below. _work: files, one thing at a time
    NSString *_device, *_name;
    NSURL *_notes;
    NSURL *(^_backups)(NSString *);
    NSMutableDictionary<NSString *, DaisySaveCopy *> *_copies;
    NSMutableDictionary<NSString *, DaisySyncGame *> *_games;
    NSMutableDictionary<NSString *, NSDictionary *> *_heads;
    NSMutableDictionary<NSString *, NSString *> *_wanted;   // game -> sum of the saves that the person chose
    NSMutableDictionary<NSString *, DaisyLink *> *_coming;
    NSMutableDictionary<NSString *, NSDictionary *> *_last; // game -> at, name, peer
    NSMutableArray<DaisyLink *> *_links;
    NSDictionary<NSString *, NSDictionary *> *_near;
    NSMutableDictionary<NSString *, NSNumber *> *_wait;     // peer -> when it may be tried again
    NSMutableSet<NSString *> *_dialing;
    NSSet<NSString *> *_off;
    NSMutableSet<NSString *> *_held, *_putting;             // both under @synchronized (_held): a game that starts, and one whose saves are being put there
    NSDictionary<NSString *, DaisySyncStatus *> *_shown;    // the main queue's
    NSArray<NSString *> *_linked;
}
- (dispatch_queue_t)queue { return _q; }
+ (DaisySync *)shared {
    static DaisySync *one;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ one = [DaisySync new]; });
    return one;
}
- (instancetype)init {
    self = [super init];
    _q = dispatch_queue_create("transplant.sync", DISPATCH_QUEUE_SERIAL);
    _work = dispatch_queue_create("transplant.sync.files", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    _copies = [NSMutableDictionary dictionary]; _games = [NSMutableDictionary dictionary]; _heads = [NSMutableDictionary dictionary];
    _wanted = [NSMutableDictionary dictionary]; _coming = [NSMutableDictionary dictionary]; _wait = [NSMutableDictionary dictionary];
    _links = [NSMutableArray array]; _dialing = [NSMutableSet set]; _held = [NSMutableSet set]; _putting = [NSMutableSet set];
    _off = [NSSet set]; _near = @{}; _shown = @{}; _linked = @[];
    return self;
}
- (void)startAs:(NSString *)device called:(NSString *)name notes:(NSURL *)notes backups:(NSURL *(^)(NSString *))backups {
    dispatch_sync(_q, ^{
        self->_device = device; self->_name = name; self->_notes = notes; self->_backups = backups;
        [fm() createDirectoryAtURL:notes withIntermediateDirectories:YES attributes:nil error:nil];
        for (NSString *n in [fm() contentsOfDirectoryAtPath:notes.path error:nil]) if ([n hasPrefix:@"Coming-"]) [fm() removeItemAtURL:[notes URLByAppendingPathComponent:n] error:nil];     // of one that was cut off
        self->_last = [NSMutableDictionary dictionaryWithDictionary:[NSDictionary dictionaryWithContentsOfURL:[notes URLByAppendingPathComponent:@"Last.plist"]] ?: @{}];
    });
}
- (void)after:(double)seconds do:(dispatch_block_t)what { dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), _q, what); }

// ---------------------------------------------------------------- the games here

- (void)setGames:(NSArray<DaisySyncGame *> *)games {
    dispatch_async(_q, ^{
        [self->_games removeAllObjects];
        for (DaisySyncGame *g in games) self->_games[g.ident] = g;
        for (NSString *ident in self->_heads.allKeys) if (!self->_games[ident]) { [self->_heads removeObjectForKey:ident]; [self->_copies removeObjectForKey:ident]; }
        [self lookAt:self->_games.allKeys];
    });
}
- (void)look { dispatch_async(_q, ^{ [self lookAt:self->_games.allKeys]; }); }
- (void)lookAt:(NSArray<NSString *> *)idents {              // on _q
    NSMutableArray<DaisySyncGame *> *all = [NSMutableArray array];
    for (NSString *i in idents) if (_games[i]) [all addObject:_games[i]];
    if (!_notes) return;
    dispatch_async(_work, ^{
        NSMutableDictionary *heads = [NSMutableDictionary dictionary];
        for (DaisySyncGame *g in all) @autoreleasepool {
            __block DaisySaveCopy *copy = nil;
            dispatch_sync(self->_q, ^{ copy = self->_copies[g.ident]; });
            if (!copy) {
                copy = [[DaisySaveCopy alloc] initWithNotes:[self->_notes URLByAppendingPathComponent:g.ident isDirectory:YES] game:g.ident title:g.title device:self->_device called:self->_name backups:self->_backups(g.ident)];
                dispatch_sync(self->_q, ^{ self->_copies[g.ident] = copy; });
            }
            copy.saves = g.root ? [[DaisySaves alloc] initWithRoot:g.root manifest:g.manifest game:g.ident title:g.title] : nil;
            copy.saves.macGame = g.macGame;
            heads[g.ident] = g.busy || ![self puts:g.ident] ? copy.head : [copy look];
            [self putDone:g.ident];
        }
        dispatch_async(self->_q, ^{ for (NSString *i in heads) if (self->_games[i]) self->_heads[i] = heads[i]; [self step]; });
    });
}
/* Its files are read or written now. NO if it is held by a game that starts. */
- (BOOL)puts:(NSString *)ident {
    __block BOOL (^open)(void) = nil;
    dispatch_sync(_q, ^{ open = self->_games[ident].open; });
    if (open && open()) return NO;
    @synchronized (_held) { if ([_held containsObject:ident]) return NO; [_putting addObject:ident]; return YES; }
}
- (void)putDone:(NSString *)ident { @synchronized (_held) { [_putting removeObject:ident]; } }
- (BOOL)hold:(NSString *)ident { @synchronized (_held) { if ([_putting containsObject:ident]) return NO; [_held addObject:ident]; return YES; } }
- (void)free:(NSString *)ident { @synchronized (_held) { [_held removeObject:ident]; } dispatch_async(_q, ^{ [self lookAt:@[ident]]; }); }
- (BOOL)isBusy:(NSString *)ident { @synchronized (_held) { if ([_held containsObject:ident]) return YES; } DaisySyncGame *g = _games[ident]; return g.busy || (g.open && g.open()); }
- (void)cleared:(NSString *)ident {
    dispatch_async(_q, ^{ DaisySaveCopy *c = self->_copies[ident]; dispatch_async(self->_work, ^{ [c cleared]; dispatch_async(self->_q, ^{ [self lookAt:@[ident]]; }); }); });
}
- (void)use:(NSURL *)backup of:(NSString *)ident then:(void (^)(NSError *))then {
    dispatch_async(_q, ^{
        DaisySaveCopy *c = self->_copies[ident];
        dispatch_async(self->_work, ^{
            NSError *e = c ? nil : [NSError errorWithDomain:@"DaisySync" code:1 userInfo:@{NSLocalizedDescriptionKey: @"The game is not ready. Try again in a moment."}];
            BOOL mine = c && [self puts:ident];
            if (c && !mine) e = [NSError errorWithDomain:@"DaisySync" code:2 userInfo:@{NSLocalizedDescriptionKey: @"Close the game first."}];
            if (mine) { [c use:backup error:&e]; [self putDone:ident]; }
            dispatch_async(dispatch_get_main_queue(), ^{ then(e); });
            dispatch_async(self->_q, ^{ [self lookAt:@[ident]]; });
        });
    });
}

// ---------------------------------------------------------------- connections

- (void)near:(NSDictionary *)peers { NSDictionary *all = [peers copy]; dispatch_async(_q, ^{ self->_near = all; [self dial]; }); }
- (NSSet<NSString *> *)off { @synchronized (self) { return _off; } }
- (void)setOff:(NSSet<NSString *> *)off {
    @synchronized (self) { _off = [off copy]; }
    dispatch_async(_q, ^{ for (DaisyLink *l in self->_links.copy) if ([off containsObject:l->peer]) nw_connection_cancel(l->c); [self->_wait removeAllObjects]; [self dial]; });
}
- (void)dial {
    NSSet *off = self.off;
    for (NSString *peer in _near) {
        BOOL there = [_dialing containsObject:peer] || [off containsObject:peer];
        for (DaisyLink *l in _links) there |= [l->peer isEqual:peer];
        if (there || _wait[peer].doubleValue > CFAbsoluteTimeGetCurrent()) continue;
        [_dialing addObject:peer];
        NSDictionary *p = _near[peer];
        nw_connection_t c = nw_connection_create(p[@"to"], parameters(@[@{@"key": p[@"key"]}], _device));
        nw_connection_set_queue(c, _q);
        __block BOOL in = NO, over = NO;
        dispatch_block_t end = ^{
            if (over) return;
            over = YES;
            [self->_dialing removeObject:peer];
            if (!in) { self->_wait[peer] = @(CFAbsoluteTimeGetCurrent() + 5); [self after:5.1 do:^{ [self dial]; }]; }
        };
        nw_connection_set_state_changed_handler(c, ^(nw_connection_state_t s, nw_error_t e) {
            (void)e;
            if (s == nw_connection_state_failed || s == nw_connection_state_waiting) nw_connection_cancel(c);
            else if (s == nw_connection_state_cancelled) { nw_connection_set_state_changed_handler(c, NULL); end(); }
            else if (s == nw_connection_state_ready) {
                sendMessage(c, @{@"v": @1, @"id": self->_device, @"name": self->_name, @"for": @"saves"}, nil);
                message(c, ^(NSDictionary *m) {
                    if (![m[@"v"] isEqual:@1] || over) { nw_connection_cancel(c); return; }
                    in = YES;
                    end();
                    [self link:c peer:peer called:p[@"name"] dialed:YES];
                });
            }
        });
        [self after:20 do:^{ if (!over) nw_connection_cancel(c); }];
        nw_connection_start(c);
    }
}
- (void)joined:(nw_connection_t)c peer:(NSString *)ident called:(NSString *)name {
    if ([self.off containsObject:ident] || !_notes) { sendLast(c, @{@"error": @"Syncing with this device is turned off there", @"later": @YES}); return; }
    for (DaisyLink *l in _links.copy) if ([l->peer isEqual:ident]) nw_connection_cancel(l->c);        // its old one is lost
    sendMessage(c, @{@"v": @1}, nil);
    [self link:c peer:ident called:name dialed:NO];
}
- (void)forget:(NSString *)peer {
    dispatch_async(_q, ^{
        NSMutableDictionary *near = [self->_near mutableCopy];
        [near removeObjectForKey:peer];
        self->_near = near;
        for (DaisyLink *l in self->_links.copy) if ([l->peer isEqual:peer]) nw_connection_cancel(l->c);
    });
}
- (void)leave { dispatch_sync(_q, ^{ self->_near = @{}; for (DaisyLink *l in self->_links.copy) nw_connection_cancel(l->c); }); }
- (void)link:(nw_connection_t)c peer:(NSString *)peer called:(NSString *)name dialed:(BOOL)dialed {
    DaisyLink *l = [DaisyLink new];
    l->c = c; l->peer = peer; l->name = name; l->dialed = dialed; l->its = @{};
    l->sent = [NSMutableDictionary dictionary]; l->refused = [NSMutableDictionary dictionary]; l->held = [NSMutableArray array];
    [_links addObject:l];
    nw_connection_set_state_changed_handler(c, ^(nw_connection_state_t s, nw_error_t e) {
        (void)e;
        if (s == nw_connection_state_failed) nw_connection_cancel(c);
        else if (s == nw_connection_state_cancelled) {
            nw_connection_set_state_changed_handler(c, NULL);
            [self->_links removeObject:l];
            for (NSString *g in self->_coming.allKeys) if (self->_coming[g] == l) [self->_coming removeObjectForKey:g];
            [self show];
            if (l->dialed) [self after:1 do:^{ [self dial]; }];
        }
    });
    fprintf(stderr, "Transplant sync: connected with %s\n", name.UTF8String);
    [self lookAt:_games.allKeys];
    [self step:l];
    [self read:l];
}

// ---------------------------------------------------------------- what goes over them

- (NSDictionary *)state {
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    NSDictionary *lines = self.options ? self.options() : @{};
    for (NSString *g in _heads) {
        NSMutableDictionary *one = [@{@"head": _heads[g]} mutableCopy];
        if ([self isBusy:g]) one[@"busy"] = @YES;
        if (_wanted[g]) one[@"wants"] = _wanted[g];
        if (lines[g]) one[@"options"] = lines[g];
        all[g] = one;
    }
    return @{@"op": @"state", @"games": all};
}
- (void)step { for (DaisyLink *l in _links.copy) [self step:l]; [self show]; }
/* Tells the other what is new here, then gives it what it lacks: one game at a time. */
- (void)step:(DaisyLink *)l {
    if (l->sending || ![_links containsObject:l]) return;
    for (NSDictionary *m in l->held) sendMessage(l->c, m, nil);
    [l->held removeAllObjects];
    NSDictionary *state = [self state];
    if (![state isEqual:l->told]) { l->told = state; sendMessage(l->c, state, nil); }
    for (NSString *g in l->its) {
        NSDictionary *mine = _heads[g], *theirs = l->its[g][@"head"];
        if (!mine || !theirs || [self isBusy:g] || [l->its[g][@"busy"] boolValue]) continue;
        DaisySaveIs is = daisy_saves_compare(mine, theirs);
        if (is == SavesSame) {
            if ([mine[@"sum"] length] && [mine[@"sum"] isEqual:theirs[@"sum"]]) {
                if (!_last[g] || CFAbsoluteTimeGetCurrent() + kCFAbsoluteTimeIntervalSince1970 - [_last[g][@"at"] doubleValue] > 60 || ![_last[g][@"peer"] isEqual:l->peer]) [self same:g with:l];
                if (![mine[@"v"] isEqual:theirs[@"v"]] || ![mine[@"past"] ?: @{} isEqual:theirs[@"past"] ?: @{}]) {
                    DaisySaveCopy *c = _copies[g];
                    dispatch_async(_work, ^{
                        NSDictionary *was = c.head;
                        [c merge:theirs];
                        NSDictionary *now = c.head;
                        if (![now isEqual:was]) dispatch_async(self->_q, ^{ if (self->_games[g]) self->_heads[g] = now; [self step]; });
                    });
                }
            }
            continue;
        }
        BOOL wanted = [mine[@"sum"] length] && [l->its[g][@"wants"] isEqual:mine[@"sum"]];
        if ((is != SavesOurs && !wanted) || [l->sent[g] isEqual:mine]) continue;
        [self give:g to:l];
        return;
    }
}
- (void)same:(NSString *)g with:(DaisyLink *)l {
    _last[g] = @{@"at": @(floor(NSDate.date.timeIntervalSince1970)), @"name": l->name, @"peer": l->peer};
    [_last writeToURL:[_notes URLByAppendingPathComponent:@"Last.plist"] error:nil];
}
static NSString *sumOf(NSURL *u, unsigned long long *size) {
    int fd = open(u.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return nil;
    CC_SHA256_CTX x;
    CC_SHA256_Init(&x);
    NSMutableData *b = [NSMutableData dataWithLength:CHUNK];
    ssize_t n;
    *size = 0;
    while ((n = read(fd, b.mutableBytes, CHUNK)) > 0) { CC_SHA256_Update(&x, b.bytes, (CC_LONG)n); *size += (unsigned long long)n; }
    close(fd);
    uint8_t h[32];
    CC_SHA256_Final(h, &x);
    NSMutableString *s = [NSMutableString string];
    for (int i = 0; i < 32; i++) [s appendFormat:@"%02x", h[i]];
    return n ? nil : s;
}
- (void)give:(NSString *)g to:(DaisyLink *)l {
    l->sending = g;
    DaisySaveCopy *copy = _copies[g];
    dispatch_async(_work, ^{
        NSError *e = nil;
        unsigned long long size = 0;
        BOOL mine = [self puts:g];
        NSURL *zip = mine ? [copy pack:&e] : nil;
        NSDictionary *head = copy.head;
        if (mine) [self putDone:g];
        NSString *sum = zip ? sumOf(zip, &size) : nil;
        int fd = sum ? open(zip.fileSystemRepresentation, O_RDONLY | O_CLOEXEC) : -1;
        [copy packed];                                      // what is open can still be read
        dispatch_async(self->_q, ^{
            if (self->_games[g]) self->_heads[g] = head;
            l->sent[g] = head;
            if (fd < 0) {
                l->sending = nil;
                l->refused[g] = e.localizedDescription ?: @"The saves could not be read.";
                [self after:30 do:^{ [l->sent removeObjectForKey:g]; [l->refused removeObjectForKey:g]; [self step]; }];
                [self step];
                return;
            }
            [l->refused removeObjectForKey:g];
            sendMessage(l->c, @{@"op": @"save", @"game": g, @"head": head, @"size": @(size), @"sha256": sum}, nil);
            [self pour:fd to:l];
            [self show];
        });
    });
}
- (void)pour:(int)fd to:(DaisyLink *)l {
    NSMutableData *b = [NSMutableData dataWithLength:CHUNK];
    ssize_t n = [_links containsObject:l] ? read(fd, b.mutableBytes, CHUNK) : 0;
    if (n < 0) nw_connection_cancel(l->c);                  // it was promised so many
    if (n <= 0) { close(fd); l->sending = nil; [self step]; return; }
    nw_connection_send(l->c, dispatch_data_create(b.bytes, (size_t)n, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT), NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, true, ^(nw_error_t e) {
        if (e) nw_connection_cancel(l->c);
        [self pour:fd to:l];
    });
}
- (void)read:(DaisyLink *)l {
    message(l->c, ^(NSDictionary *m) {
        NSString *op = text(m, @"op", 10), *g = text(m, @"game", 100);
        if ([op isEqual:@"state"] && [m[@"games"] isKindOfClass:NSDictionary.class]) { [self heard:m[@"games"] from:l]; [self read:l]; }
        else if ([op isEqual:@"save"] && g) [self coming:m to:g from:l];
        else if ([op isEqual:@"took"] && g) { [l->refused removeObjectForKey:g]; [self same:g with:l]; [self show]; [self read:l]; }
        else if ([op isEqual:@"no"] && g) {
            l->refused[g] = text(m, @"why", 400) ?: @"It could not be saved there.";
            [self after:20 do:^{ [l->sent removeObjectForKey:g]; [self step]; }];
            [self show];
            [self read:l];
        } else nw_connection_cancel(l->c);
    });
}
- (void)heard:(NSDictionary *)games from:(DaisyLink *)l {
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    NSDictionary *lines = self.options ? self.options() : @{};
    for (NSString *g in games) {
        NSDictionary *one = games[g];
        if (!_games[g] || ![one isKindOfClass:NSDictionary.class] || !daisy_saves_head(one[@"head"])) continue;
        NSMutableDictionary *it = [@{@"head": one[@"head"]} mutableCopy];
        if ([one[@"busy"] isEqual:@YES]) it[@"busy"] = @YES;
        if (text(one, @"wants", 64)) it[@"wants"] = one[@"wants"];
        all[g] = it;
        if (![l->its[g] isEqual:it]) { [l->sent removeObjectForKey:g]; [l->refused removeObjectForKey:g]; }
        NSDictionary *o = [one[@"options"] isKindOfClass:NSDictionary.class] ? one[@"options"] : nil;
        NSString *line = [o[@"line"] isKindOfClass:NSString.class] ? o[@"line"] : nil;
        if ((line ? line.length <= LONGEST_LINE && ![line rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].length : o && !o[@"line"]) && [o[@"at"] isKindOfClass:NSNumber.class] &&
            [o[@"at"] longLongValue] > [lines[g][@"at"] longLongValue] && self.takeOptions) self.takeOptions(g, line, [o[@"at"] longLongValue]);
    }
    l->its = all;
    [self step];                                            // the others may want the options too
}
/* Saves that come in: to a file, checked, then in place of the ones here if nothing is lost by it. */
- (void)coming:(NSDictionary *)m to:(NSString *)g from:(DaisyLink *)l {
    unsigned long long size = [m[@"size"] isKindOfClass:NSNumber.class] && [m[@"size"] longLongValue] > 0 ? [m[@"size"] unsignedLongLongValue] : 0;
    NSString *sum = text(m, @"sha256", 64);
    if (!size || size > 1ull << 32 || !sum || !daisy_saves_head(m[@"head"]) || !_games[g]) { nw_connection_cancel(l->c); return; }
    NSURL *file = [_notes URLByAppendingPathComponent:[NSString stringWithFormat:@"Coming-%@.zip", NSUUID.UUID.UUIDString]];
    int fd = open(file.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
    _coming[g] = l;
    [self show];
    CC_SHA256_CTX *x = malloc(sizeof *x);
    CC_SHA256_Init(x);
    [self fill:fd left:size sum:x good:fd >= 0 on:l then:^(BOOL here, BOOL written) {
        uint8_t h[32];
        CC_SHA256_Final(h, x);
        free(x);
        if (fd >= 0) close(fd);
        NSMutableString *s = [NSMutableString string];
        for (int i = 0; i < 32; i++) [s appendFormat:@"%02x", h[i]];
        if (!here) { [fm() removeItemAtURL:file error:nil]; nw_connection_cancel(l->c); return; }
        NSString *why = !written ? @"There is not enough room for the saves." : [s isEqual:sum] ? nil : @"The saves were damaged on the way.";
        DaisySaveCopy *copy = self->_copies[g];
        BOOL chosen = [self->_wanted[g] isEqual:m[@"head"][@"sum"]], busy = [self isBusy:g];
        dispatch_async(self->_work, ^{
            NSError *e = nil;
            NSString *no = why;
            if (!no && (!copy || busy || ![self puts:g])) no = @"The game is open there.";
            else if (!no) {
                if (![copy take:file head:m[@"head"] chosen:chosen error:&e]) no = e.localizedDescription;
                [self putDone:g];
            }
            [fm() removeItemAtURL:file error:nil];
            NSDictionary *now = copy.head;
            dispatch_async(self->_q, ^{
                if (self->_coming[g] == l) [self->_coming removeObjectForKey:g];
                if (now && self->_games[g]) self->_heads[g] = now;
                if (no) fprintf(stderr, "Transplant sync: %s was not taken from %s: %s\n", g.UTF8String, l->name.UTF8String, no.UTF8String);
                else { [self->_wanted removeObjectForKey:g]; [self same:g with:l]; }
                [l->held addObject:no ? @{@"op": @"no", @"game": g, @"why": no} : @{@"op": @"took", @"game": g}];
                [self step];
                [self read:l];
            });
        });
    }];
}
- (void)fill:(int)fd left:(unsigned long long)left sum:(CC_SHA256_CTX *)x good:(BOOL)good on:(DaisyLink *)l then:(void (^)(BOOL here, BOOL written))then {
    if (!left) { then(YES, good); return; }
    nw_connection_receive(l->c, 1, (uint32_t)MIN(left, (unsigned long long)CHUNK), ^(dispatch_data_t d, nw_content_context_t c, bool end, nw_error_t e) {
        (void)c; (void)end;
        size_t n = d ? dispatch_data_get_size(d) : 0;
        if (!n || (e && n < left)) { then(NO, NO); return; }
        __block BOOL ok = good;
        dispatch_data_apply(d, ^bool(dispatch_data_t r, size_t at, const void *p, size_t len) {
            (void)r; (void)at;
            CC_SHA256_Update(x, p, (CC_LONG)len);
            for (size_t w = 0; ok && w < len;) { ssize_t k = write(fd, (const char *)p + w, len - w); if (k < 0 && errno == EINTR) continue; if (k <= 0) ok = NO; else w += (size_t)k; }
            return true;                                    // the rest is read even when the disk is full: another message is behind it
        });
        [self fill:fd left:left - n sum:x good:ok on:l then:then];
    });
}

// ---------------------------------------------------------------- what the person sees and says

- (void)show {
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    for (NSString *g in _heads) {
        DaisySyncStatus *s = [DaisySyncStatus new];
        s.mine = _heads[g];
        if (_last[g]) { s.last = [NSDate dateWithTimeIntervalSince1970:[_last[g][@"at"] doubleValue]]; s.name = _last[g][@"name"]; }
        for (DaisyLink *l in _links) {
            NSDictionary *theirs = l->its[g][@"head"];
            if (!theirs) continue;
            DaisySaveIs is = daisy_saves_compare(_heads[g], theirs);
            DaisySyncIs now = _coming[g] == l || (_wanted[g] && [_wanted[g] isEqual:theirs[@"sum"]]) ? SyncComing : is == SavesSplit ? SyncSplit : is == SavesTheirs ? SyncWaiting :
                is == SavesOurs ? (l->refused[g] ? SyncFailed : SyncSending) : SyncSame;
            static const int first[] = {[SyncAlone] = 0, [SyncSame] = 1, [SyncFailed] = 2, [SyncSending] = 3, [SyncWaiting] = 4, [SyncComing] = 6, [SyncSplit] = 5};
            if (first[now] <= first[s.is]) continue;
            s.is = now; s.peer = l->peer; s.name = l->name; s.theirs = theirs; s.problem = l->refused[g];
        }
        all[g] = s;
    }
    NSArray *linked = [_links valueForKey:@"peer"];
    dispatch_async(dispatch_get_main_queue(), ^{ self->_shown = all; self->_linked = linked; [NSNotificationCenter.defaultCenter postNotificationName:DaisySyncChanged object:self]; });
}
- (DaisySyncStatus *)statusOf:(NSString *)game { return _shown[game]; }
- (NSArray<NSString *> *)linked { return _linked; }
- (void)keepMine:(NSString *)g {
    dispatch_async(_q, ^{
        [self->_wanted removeObjectForKey:g];
        NSMutableArray *others = [NSMutableArray array];
        for (DaisyLink *l in self->_links) if (l->its[g][@"head"] && daisy_saves_compare(self->_heads[g], l->its[g][@"head"]) == SavesSplit) [others addObject:l->its[g][@"head"]];
        DaisySaveCopy *c = self->_copies[g];
        dispatch_async(self->_work, ^{
            for (NSDictionary *h in others) [c keepOver:h];
            NSDictionary *now = c.head;
            dispatch_async(self->_q, ^{ if (self->_games[g] && now) self->_heads[g] = now; [self step]; });
        });
    });
}
- (void)take:(NSString *)g from:(NSString *)peer {
    dispatch_async(_q, ^{
        for (DaisyLink *l in self->_links) if ([l->peer isEqual:peer] && [l->its[g][@"head"][@"sum"] length]) self->_wanted[g] = l->its[g][@"head"][@"sum"];
        [self step];
    });
}
@end
