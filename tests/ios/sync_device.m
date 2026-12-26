/* An iPhone or iPad for test_sync_devices.py, as a command: sync_device -DaisyNearbyID <id> with DAISY_NEARBY_TEST_DIR. Its game is in
 * game, and what a person does is a line in a file named do. It says each new thing it would show. */
#import "../../ios/Nearby.h"
#import "../../ios/SyncLink.h"
static NSURL *dir;
static NSURL *in(NSString *n) { return [dir URLByAppendingPathComponent:n]; }
static void say(NSString *s) { static NSMutableDictionary *was; was = was ?: [NSMutableDictionary dictionary]; NSString *k = [s componentsSeparatedByString:@" "][0]; if ([was[k] isEqual:s]) return; was[k] = s; puts(s.UTF8String); fflush(stdout); }
static void games(BOOL busy) {
    DaisySyncGame *g = [DaisySyncGame new];
    g.ident = @"test.game"; g.title = @"Test"; g.busy = busy;
    if ([in(@"game") checkResourceIsReachableAndReturnError:nil]) { g.root = in(@"game"); g.manifest = in(@"GameFiles.plist"); }
    [DaisySync.shared setGames:@[g]];
}
int main(void) {
    dir = [NSURL fileURLWithPath:@(getenv("DAISY_NEARBY_TEST_DIR"))];
    DaisyNearby *n = DaisyNearby.shared;
    DaisySync *s = DaisySync.shared;
    NSString *me = [NSUserDefaults.standardUserDefaults stringForKey:@"DaisyNearbyID"];
    n.name = [@"Device " stringByAppendingString:me]; n.model = @"iPad";
    [s startAs:me called:n.name notes:in(@"notes") backups:^NSURL *(NSString *g) { (void)g; return in(@"Backups"); }];
    s.options = ^{ NSDictionary *d = [NSDictionary dictionaryWithContentsOfURL:in(@"options.plist") error:nil]; return d ? @{@"test.game": d} : @{}; };
    s.takeOptions = ^(NSString *g, NSString *line, long long at) { (void)g; [@{@"line": line, @"at": @(at)} writeToURL:in(@"options.plist") error:nil]; };
    n.syncs = YES;
    n.ask = ^(NSString *other, NSString *number, void (^answer)(BOOL)) { say([NSString stringWithFormat:@"number %@ %@", number, other]); answer(![in(@"refuse") checkResourceIsReachableAndReturnError:nil]); };
    n.covers = ^{ NSString *t = [NSString stringWithContentsOfURL:in(@"cover.at") encoding:NSUTF8StringEncoding error:nil]; return @{@"test.game": @(t.longLongValue)}; };
    n.cover = ^(NSString *g) { (void)g; return [NSData dataWithContentsOfURL:in(@"cover")]; };
    n.takeCover = ^BOOL(NSString *g, NSData *d, long long at) { if (llabs(at) <= llabs(DaisyNearby.shared.covers()[g].longLongValue)) return NO; [d writeToURL:in(@"cover") atomically:YES]; return [@(at).stringValue writeToURL:in(@"cover.at") atomically:YES encoding:NSUTF8StringEncoding error:nil]; };
    n.take = ^NSError *(NSDictionary *w, NSURL *f, void (^news)(unsigned long long, unsigned long long)) { (void)news; [NSFileManager.defaultManager moveItemAtURL:f toURL:in([@"got-" stringByAppendingString:w[@"name"]]) error:nil]; return nil; };
    [NSNotificationCenter.defaultCenter addObserverForName:DaisySyncChanged object:nil queue:nil usingBlock:^(NSNotification *x) {
        (void)x;
        DaisySyncStatus *t = [s statusOf:@"test.game"];
        say([NSString stringWithFormat:@"is %@ %@", @[@"alone", @"same", @"sending", @"waiting", @"coming", @"split", @"failed"][(NSUInteger)t.is], t.problem ?: t.peer ?: @""]);
        say([@"linked " stringByAppendingString:[[s.linked sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","]]);
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:DaisyNearbyChanged object:nil queue:nil usingBlock:^(NSNotification *x) {
        (void)x;
        if (n.problem) say([@"problem " stringByAppendingString:n.problem]);
        say([@"paired " stringByAppendingString:[[n.macs valueForKey:@"name"] componentsJoinedByString:@","]]);
        if (n.out) say([NSString stringWithFormat:@"out %@ %@", @[@"preparing", @"connecting", @"waiting", @"sending", @"checking", @"paused", @"done", @"failed"][(NSUInteger)n.out.is], n.out.why ?: @""]);
    }];
    games(NO);
    n.open = YES;
    n.pairing = YES;
    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(t, DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC, 0);
    dispatch_source_set_event_handler(t, ^{
        NSString *line = [NSString stringWithContentsOfURL:in(@"do") encoding:NSUTF8StringEncoding error:nil];
        if (!line) return;
        [NSFileManager.defaultManager removeItemAtURL:in(@"do") error:nil];
        NSArray<NSString *> *w = [line componentsSeparatedByString:@" "];
        if ([w[0] isEqual:@"pair"]) [n pretend:w[1] port:w[2] to:YES];
        if ([w[0] isEqual:@"near"]) [n pretend:w[1] port:w[2] to:NO];
        if ([w[0] isEqual:@"look"]) games(NO);
        if ([w[0] isEqual:@"play"]) games(YES);
        if ([w[0] isEqual:@"hold"]) say([NSString stringWithFormat:@"held %d", [s hold:@"test.game"]]);
        if ([w[0] isEqual:@"free"]) [s free:@"test.game"];
        if ([w[0] isEqual:@"keep"]) [s keepMine:@"test.game"];
        if ([w[0] isEqual:@"take"]) [s take:@"test.game" from:w[1]];
        if ([w[0] isEqual:@"off"]) s.off = [NSSet setWithObject:w[1]];
        if ([w[0] isEqual:@"on"]) s.off = [NSSet set];
        if ([w[0] isEqual:@"covers"]) [n coversChanged];
        if ([w[0] isEqual:@"forget"]) [n forget:w[1]];
        if ([w[0] isEqual:@"pause"]) [n.out pause];
        if ([w[0] isEqual:@"resume"]) [n.out resume];
        if ([w[0] isEqual:@"send"]) {
            DaisyParcel *p = [DaisyParcel new];
            p.kind = @"files"; p.game = @"test.game";
            p.file = ^NSURL *(void (^news)(unsigned long long, unsigned long long), NSError **e) { (void)news; (void)e; return in(@"Files.zip"); };
            [n send:@[p] title:@"Test" to:w[1]];
        }
        say([@"did " stringByAppendingString:line]);
    });
    dispatch_resume(t);
    dispatch_main();
}
