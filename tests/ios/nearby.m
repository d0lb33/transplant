/* The device's side of ios/Nearby.h as a command, for nearby.sh. It agrees to every number, or to none with DAISY_NEARBY_TEST_NO,
 * and says what it was given. */
#import "../../ios/Nearby.h"
int main(void) {
    DaisyNearby *n = DaisyNearby.shared;
    NSString *dir = @(getenv("DAISY_NEARBY_TEST_DIR"));
    n.name = @"Test iPad";
    n.ask = ^(NSString *mac, NSString *number, void (^answer)(BOOL)) { printf("number %s from %s\n", number.UTF8String, mac.UTF8String); fflush(stdout); answer(!getenv("DAISY_NEARBY_TEST_NO")); };
    n.withdrawn = ^{ puts("withdrawn"); fflush(stdout); };
    BOOL (^told)(NSString *) = ^BOOL(NSString *word) { return [NSFileManager.defaultManager removeItemAtPath:[dir stringByAppendingPathComponent:word] error:nil]; };
    [NSNotificationCenter.defaultCenter addObserverForName:DaisyNearbyChanged object:nil queue:nil usingBlock:^(NSNotification *x) {      // a person who stops the first big one
        (void)x;
        NSString *mark = [dir stringByAppendingPathComponent:@"stop"];
        if (n.done > 50 << 20 && [n.step isEqual:@"Receiving"] && [NSFileManager.defaultManager removeItemAtPath:mark error:nil]) [n stop];
        static NSString *was;
        NSString *now = n.held ?: n.problem ?: n.step ?: @"nothing";
        if (![now isEqual:was]) { printf("shows %s at %llu of %llu\n", now.UTF8String, n.done, n.total); fflush(stdout); }
        was = now;
    }];
    n.refuse = ^NSString *(NSDictionary *w) { return [w[@"game"] isEqual:@"test.refused"] ? @"Not this one" : nil; };
    n.already = ^BOOL(NSDictionary *w) { return [w[@"game"] isEqual:@"test.already"]; };
    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());      // the person's hands
    dispatch_source_set_timer(t, DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC, 0);
    dispatch_source_set_event_handler(t, ^{ if (told(@"pause")) [n pause]; if (told(@"resume")) [n resume]; if (told(@"discard")) [n discard]; if (told(@"covers")) [n coversChanged]; });
    dispatch_resume(t);
    n.stock = ^{
        NSArray *old = [[NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:@"old"] encoding:NSUTF8StringEncoding error:nil] componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];     // a game on it: name, abi, sum
        NSMutableDictionary *games = [@{@"test.game": @{@"package": @5, @"data": @6, @"zip": @7, @"sum": @"x"}} mutableCopy];
        if (old) games[old[0]] = @{@"package": @5, @"data": @6, @"zip": @0, @"sum": @"", @"abi": old[1], @"sent": old[2]};
        return @{@"games": games, @"zips": @[@8]};
    };
    /* An app with a starter: its engine's time is in the file runs. A new engine starts after a second and a half, after the
     * file open (a game) is gone, or not at all with the file breaks. */
    NSString *runs = [dir stringByAppendingPathComponent:@"runs"];
    __block long long next = 0, failed = 0;
    __block CFAbsoluteTime came = 0;
    if ([NSFileManager.defaultManager fileExistsAtPath:runs]) n.about = ^{
        NSMutableDictionary *me = [@{@"made": @([NSString stringWithContentsOfFile:runs encoding:NSUTF8StringEncoding error:nil].longLongValue), @"starter": @1, @"shell": @"s", @"build": @"4"} mutableCopy];
        BOOL open = [NSFileManager.defaultManager fileExistsAtPath:[dir stringByAppendingPathComponent:@"open"]];
        if (next && !open && !DaisyNearby.shared.coming && CFAbsoluteTimeGetCurrent() - came > 1.5) {
            if (told(@"breaks")) failed = next; else { me[@"made"] = @(next); [[NSString stringWithFormat:@"%lld", next] writeToFile:runs atomically:YES encoding:NSUTF8StringEncoding error:nil]; }
            next = 0;
        }
        if (next) me[@"holds"] = open ? @"Close Test Game there" : @"";
        if (failed) { me[@"failed"] = @(failed); me[@"why"] = @"It closed each time it started"; }
        return me;
    };
    n.find = ^NSArray<NSURL *> *(NSDictionary *w) {
        NSURL *u = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:[@"left-" stringByAppendingString:w[@"name"]]]];
        return [u checkResourceIsReachableAndReturnError:nil] ? @[u] : nil;
    };
    n.take = ^NSError *(NSDictionary *w, NSURL *file, void (^news)(unsigned long long, unsigned long long)) {
        news(1, 2);
        if (told(@"moves-and-dies")) {                      // as when the app was ended while it prepared a game's files
            [NSFileManager.defaultManager moveItemAtURL:file toURL:[NSURL fileURLWithPath:[dir stringByAppendingPathComponent:[@"left-" stringByAppendingString:w[@"name"]]]] error:nil];
            abort();
        }
        if (told(@"dies")) abort();
        if (told(@"throws")) [NSException raise:NSMallocException format:@"unable to allocate"];
        [NSFileManager.defaultManager moveItemAtURL:file toURL:[NSURL fileURLWithPath:[dir stringByAppendingPathComponent:[@"got-" stringByAppendingString:w[@"name"]]]] error:nil];
        printf("took %s %s: %s, %d of %d\n", [w[@"kind"] UTF8String], [w[@"name"] UTF8String], [w[@"title"] UTF8String], [w[@"part"] intValue], [w[@"of"] intValue]);
        if ([w[@"kind"] isEqual:@"engine"]) { next = [[NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:@"made"] encoding:NSUTF8StringEncoding error:nil] longLongValue]; came = CFAbsoluteTimeGetCurrent(); failed = 0; }
        fflush(stdout);
        return nil;
    };
    /* Covers as files: <game>.cover, with when it was chosen in <game>.at. One in new-<game>.cover is the person's choice here. */
    NSString *(^path)(NSString *, NSString *) = ^(NSString *game, NSString *end) { return [dir stringByAppendingPathComponent:[game stringByAppendingString:end]]; };
    n.covers = ^{
        NSMutableDictionary *all = [NSMutableDictionary dictionary];
        for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) if ([f hasSuffix:@".at"])
            all[f.stringByDeletingPathExtension] = @([NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:f] encoding:NSUTF8StringEncoding error:nil].longLongValue);
        return all;
    };
    n.cover = ^(NSString *game) { return [NSData dataWithContentsOfFile:path(game, @".cover")]; };
    n.takeCover = ^BOOL(NSString *game, NSData *d, long long at) {
        long long mine = [DaisyNearby.shared.covers()[game] longLongValue];
        if (!DaisyNearby.shared.covers()[game] || llabs(at) <= llabs(mine)) { printf("cover of %s was not later\n", game.UTF8String); return NO; }
        if (d) [d writeToFile:path(game, @".cover") atomically:YES]; else [NSFileManager.defaultManager removeItemAtPath:path(game, @".cover") error:nil];
        [[NSString stringWithFormat:@"%lld", at] writeToFile:path(game, @".at") atomically:YES encoding:NSUTF8StringEncoding error:nil];
        return YES;
    };
    /* Names: <game>.name has the time, a space and the name. */
    n.names = ^{
        NSMutableDictionary *all = [NSMutableDictionary dictionary];
        for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) if ([f hasSuffix:@".name"]) {
            NSString *t = [NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:f] encoding:NSUTF8StringEncoding error:nil];
            NSUInteger at = [t rangeOfString:@" "].location;
            all[f.stringByDeletingPathExtension] = @{@"at": @(t.longLongValue), @"name": [[t substringFromIndex:at + 1] stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]};
        }
        return all;
    };
    n.takeName = ^BOOL(NSString *game, NSString *name, long long at) {
        if (!DaisyNearby.shared.covers()[game] || at <= [DaisyNearby.shared.names()[game][@"at"] longLongValue]) return NO;
        return [[NSString stringWithFormat:@"%lld %@\n", at, name] writeToFile:path(game, @".name") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    };
    n.logFolder = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"logs"]];
    n.logs = getenv("DAISY_NEARBY_TEST_LOGS") != NULL;
    n.open = !getenv("DAISY_NEARBY_TEST_PLAYS");
    n.pairing = !getenv("DAISY_NEARBY_TEST_PORT");
    [n recall];
    dispatch_main();
}
