#import "SaveSync.h"
#include <CommonCrypto/CommonDigest.h>
#include <dirent.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

static NSFileManager *fm(void) { return NSFileManager.defaultManager; }
static NSError *fail(NSString *s) { return [NSError errorWithDomain:@"DaisySaveSync" code:1 userInfo:@{NSLocalizedDescriptionKey: s}]; }

// ---------------------------------------------------------------- which one is later

static BOOL whole(id n, long long least) { return [n isKindOfClass:NSNumber.class] && [n doubleValue] == (double)[n longLongValue] && [n longLongValue] >= least && [n longLongValue] < 1ll << 53; }
static BOOL isSum(id s) { return [s isKindOfClass:NSString.class] && (![s length] || ([s length] == 64 && ![s rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"].invertedSet].length)); }
static BOOL isCounts(id v) {
    if (![v isKindOfClass:NSDictionary.class] || [v count] > 200) return NO;
    for (id k in v) if (![k isKindOfClass:NSString.class] || ![k length] || [k length] > 80 || !whole(v[k], 1)) return NO;
    return YES;
}
BOOL daisy_saves_head(id h) {
    if (![h isKindOfClass:NSDictionary.class] || !isCounts(h[@"v"]) || !isCounts(h[@"past"] ?: @{}) || !isSum(h[@"sum"])) return NO;
    if (!whole(h[@"files"], 0) || !whole(h[@"bytes"], 0) || !whole(h[@"at"], 0) || ![h[@"on"] isKindOfClass:NSString.class] || [h[@"on"] length] > 200) return NO;
    return [h[@"sum"] length] || ![h[@"files"] longLongValue];
}
static BOOL in(NSDictionary *a, NSDictionary *b) {          // all counts of a, in b
    for (NSString *k in a) if ([b[k] longLongValue] < [a[k] longLongValue]) return NO;
    return YES;
}
static NSDictionary *most(NSDictionary *a, NSDictionary *b) {
    NSMutableDictionary *v = [NSMutableDictionary dictionaryWithDictionary:a ?: @{}];
    for (NSString *k in b) v[k] = @(MAX([v[k] longLongValue], [b[k] longLongValue]));
    return v;
}
static BOOL has(NSDictionary *a, NSDictionary *b) { return in(b[@"v"], most(a[@"v"], a[@"past"])); }      // b went into a, or was passed over for it
DaisySaveIs daisy_saves_compare(NSDictionary *mine, NSDictionary *theirs) {
    NSString *a = mine[@"sum"] ?: @"", *b = theirs[@"sum"] ?: @"";
    if ([a isEqual:b]) return SavesSame;
    if (!a.length) return has(mine, theirs) ? SavesSame : SavesTheirs;       // deleted here, unless theirs is newer than that
    if (!b.length) return has(theirs, mine) ? SavesSame : SavesOurs;
    BOOL ours = has(mine, theirs), its = has(theirs, mine);
    return ours == its ? SavesSplit : ours ? SavesOurs : SavesTheirs;        // equal counts for different saves: one was put back from a backup of the device
}
static NSDictionary *none(void) { return @{@"v": @{}, @"past": @{}, @"sum": @"", @"files": @0, @"bytes": @0, @"at": @0, @"on": @""}; }

// ---------------------------------------------------------------- the copy

@implementation DaisySaveCopy { NSURL *_notes, *_backups; NSString *_ident, *_title, *_device, *_name; NSMutableDictionary *_is; }
/* _is, kept in state.plist: head; seen: the files as they were then; count: this device's own, which never goes back; taking: the
 * backup that was made ("" if there was nothing) before another device's saves were put in place, until they are; was: head, seen and
 * folder of the game while its folder is out of reach. */
- (instancetype)initWithNotes:(NSURL *)notes game:(NSString *)ident title:(NSString *)title device:(NSString *)device called:(NSString *)name backups:(NSURL *)backups {
    self = [super init];
    _notes = notes; _ident = ident; _title = title; _device = device; _name = name; _backups = backups;
    [fm() createDirectoryAtURL:notes withIntermediateDirectories:YES attributes:nil error:nil];
    NSDictionary *was = [NSDictionary dictionaryWithContentsOfURL:[self own:@"state.plist"]];
    _is = [NSMutableDictionary dictionaryWithDictionary:was ?: @{}];
    if (!daisy_saves_head(_is[@"head"])) _is[@"head"] = none();
    if (!whole(_is[@"count"], 0)) _is[@"count"] = _is[@"head"][@"v"][_device] ?: @0;
    return self;
}
- (NSURL *)own:(NSString *)name { return [_notes URLByAppendingPathComponent:name]; }
- (BOOL)write { return [[NSPropertyListSerialization dataWithPropertyList:_is format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil] writeToURL:[self own:@"state.plist"] options:NSDataWritingAtomic error:nil]; }
- (NSDictionary *)head { @synchronized (self) { return _is[@"head"]; } }
- (NSURL *)keptZip { return [self own:@"Kept.zip"]; }
/* What tells that a file was written, a plist. The time to the nanosecond: a game can write one of the same size twice in a second. */
- (NSDictionary *)seen:(NSDictionary *)files {
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    for (NSString *p in files) {
        struct stat st;
        if (!lstat([_saves at:p].fileSystemRepresentation, &st)) all[p] = [NSString stringWithFormat:@"%lld %lld.%ld %llu", (long long)st.st_size, (long long)st.st_mtimespec.tv_sec, st.st_mtimespec.tv_nsec, (unsigned long long)st.st_ino];
    }
    return all;
}
/* The same right after saves were put there, which have the times they had. One that is newer than when that began was written by the
 * game since, so it is left out, and the next look reads it. */
- (NSDictionary *)seenSince:(time_t)began {
    NSDictionary *files = [_saves files];
    NSMutableDictionary *all = [[self seen:files] mutableCopy];
    for (NSString *p in files) if ([files[p][1] longLongValue] >= began) [all removeObjectForKey:p];
    return all;
}
/* The names as Windows tells them apart, and what is in the files. nil if one cannot be read. */
- (NSString *)sumOf:(NSDictionary *)files {
    NSMutableDictionary<NSString *, NSString *> *names = [NSMutableDictionary dictionary];
    for (NSString *p in files) names[p.precomposedStringWithCanonicalMapping.lowercaseString] = p;
    CC_SHA256_CTX all;
    CC_SHA256_Init(&all);
    NSMutableData *b = [NSMutableData dataWithLength:1 << 18];
    for (NSString *key in [names.allKeys sortedArrayUsingSelector:@selector(compare:)]) @autoreleasepool {
        int fd = open([_saves at:names[key]].fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) return nil;
        CC_SHA256_CTX one;
        CC_SHA256_Init(&one);
        ssize_t n;
        while ((n = read(fd, b.mutableBytes, b.length)) > 0) CC_SHA256_Update(&one, b.bytes, (CC_LONG)n);
        close(fd);
        if (n < 0) return nil;
        uint8_t h[32];
        CC_SHA256_Final(h, &one);
        NSData *name = [key dataUsingEncoding:NSUTF8StringEncoding];
        CC_SHA256_Update(&all, name.bytes, (CC_LONG)name.length);
        CC_SHA256_Update(&all, "", 1);
        CC_SHA256_Update(&all, h, 32);
    }
    uint8_t h[32];
    CC_SHA256_Final(h, &all);
    NSMutableString *s = [NSMutableString string];
    for (int i = 0; i < 32; i++) [s appendFormat:@"%02x", h[i]];
    return s;
}
- (long long)next { long long n = MAX([_is[@"count"] longLongValue], [most(_is[@"head"][@"v"], _is[@"head"][@"past"])[_device] longLongValue]) + 1; _is[@"count"] = @(n); return n; }
- (void)now:(NSDictionary *)files sum:(NSString *)sum {
    long long bytes = 0, at = 0;
    for (NSArray *f in files.allValues) { bytes += [f[0] longLongValue]; at = MAX(at, [f[1] longLongValue]); }
    NSMutableDictionary *v = [_is[@"head"][@"v"] mutableCopy];
    v[_device] = @([self next]);
    _is[@"head"] = @{@"v": v, @"past": _is[@"head"][@"past"] ?: @{}, @"sum": sum, @"files": @(files.count), @"bytes": @(bytes), @"at": @(at), @"on": _name};
}
/* NO: the system does not let this app read the game's folder, as macOS can. Then nothing in it seems to be there, which is not to be
 * taken for saves that are gone. */
- (BOOL)readable {
    DIR *d = opendir([_saves at:@""].fileSystemRepresentation);
    if (d) closedir(d);
    return d || errno == ENOENT;
}
- (NSDictionary *)look { @synchronized (self) {
    NSURL *kept = [self keptZip];
    BOOL keeps = [kept checkResourceIsReachableAndReturnError:nil];
    if (!_saves) {
        if (!keeps && [_is[@"head"][@"sum"] length]) {      // the game was here, and its folder is out of reach now
            _is[@"was"] = @{@"head": _is[@"head"], @"seen": _is[@"seen"] ?: @{}, @"folder": _is[@"folder"] ?: @""};
            _is[@"head"] = none(); _is[@"seen"] = @{};
            [self write];
        }
        return _is[@"head"];
    }
    if (![self readable]) return _is[@"head"];
    if (_is[@"taking"]) [self undo];
    NSDictionary *files = [_saves files], *seen = [self seen:files], *was = _is[@"was"];
    struct stat st;
    NSString *folder = stat([_saves at:@""].fileSystemRepresentation, &st) ? @"" : [NSString stringWithFormat:@"%llu %ld", (unsigned long long)st.st_ino, (long)st.st_birthtimespec.tv_sec];
    /* The game's folder is back. What was kept here meanwhile takes its place if nobody played here and it is the later one. If somebody
     * did, both are there: this one goes on from what it was, and what was kept, which other devices have, becomes a backup. */
    if (files.count && (was || keeps)) {
        BOOL same = [was[@"folder"] isEqual:folder];
        NSDictionary *mine = same ? was[@"head"] : none();
        NSString *name = nil;
        if (keeps && same && [seen isEqual:was[@"seen"]] && daisy_saves_compare(mine, _is[@"head"]) == SavesTheirs) {
            time_t began = time(NULL);
            if (![self keepAs:daisyBeforeSync name:&name error:nil] || ![self place:kept backup:name error:nil]) return mine;
            _is[@"seen"] = [self seenSince:began];
            files = [_saves files]; seen = [self seen:files];
            [_is removeObjectForKey:@"taking"];
        } else {
            DaisySaves *now = _saves;
            _saves = nil;
            BOOL safe = !keeps || [self keepAs:daisyNotChosen name:&name error:nil];
            _saves = now;
            if (!safe) return mine;
            _is[@"head"] = mine;
            _is[@"seen"] = same ? was[@"seen"] : @{};
        }
        [fm() removeItemAtURL:kept error:nil];
        [_is removeObjectForKey:@"was"];
        [self write];
    }
    /* Another folder than the last time has a game that began anew. Its first files know nothing of the saves that were in the old
     * one, so they do not count as later than those. */
    if (files.count && [_is[@"head"][@"sum"] length] && ![folder isEqual:_is[@"folder"]] && ![seen isEqual:_is[@"seen"]]) _is[@"head"] = none();
    if (![folder isEqual:_is[@"folder"]]) { _is[@"folder"] = folder; [self write]; }
    if ([seen isEqual:_is[@"seen"] ?: @{}] && (files.count || ![_is[@"head"][@"sum"] length])) return _is[@"head"];
    if (!files.count) {
        /* The person did not delete them with Transplant, or it would have been told: they were lost with the game's folder. This
         * copy then says nothing, so another device's comes back. */
        [_is removeObjectForKey:@"was"];
        time_t began = time(NULL);
        if ([_is[@"head"][@"sum"] length] && keeps && [_saves restore:kept error:nil]) {        // it was only kept here until now
            [fm() removeItemAtURL:kept error:nil];
            _is[@"seen"] = [self seenSince:began];
        } else { _is[@"head"] = none(); _is[@"seen"] = @{}; }
        [self write];
        return _is[@"head"];
    }
    NSString *sum = [self sumOf:files];
    if (!sum) return _is[@"head"];                          // one cannot be read now: nothing is said about it
    if (![sum isEqual:_is[@"head"][@"sum"]]) {
        [self now:files sum:sum];
        fprintf(stderr, "Transplant sync: %s was played here, change %lld\n", _ident.UTF8String, [_is[@"count"] longLongValue]);
    }
    _is[@"seen"] = seen;
    [self write];
    return _is[@"head"];
} }
/* The app ended while it put another device's saves in place: what is there is half of each. */
- (void)undo {
    NSString *name = _is[@"taking"];
    NSURL *backup = name.length ? [_backups URLByAppendingPathComponent:name] : nil;
    BOOL ok = backup && [_saves restore:backup error:nil];
    fprintf(stderr, "Transplant sync: %s was cut off. %s\n", _ident.UTF8String, ok ? "Its saves are back as they were" : "They are taken again");
    if (!ok) _is[@"head"] = none();
    _is[@"seen"] = [self seen:[_saves files]];
    [_is removeObjectForKey:@"taking"];
    [self write];
}
- (NSURL *)pack:(NSError **)error { @synchronized (self) {
    NSDictionary *h = [self look];
    if (![h[@"sum"] length]) { *error = fail(@"There are no saves to send."); return nil; }
    NSURL *kept = [self keptZip];
    if (!_saves) {
        if ([kept checkResourceIsReachableAndReturnError:nil]) return kept;
        _is[@"head"] = none();
        [self write];
        *error = fail(@"The kept saves are gone.");
        return nil;
    }
    [self packed];
    NSURL *made = [_saves backUpInto:[self own:@"Packed"] device:_name why:nil progress:nil error:error];
    if (made && ![[self look] isEqual:h]) { [self packed]; *error = fail(@"The saves changed while they were read."); return nil; }
    return made;
} }
- (void)packed { [fm() removeItemAtURL:[self own:@"Packed"] error:nil]; }

/* What is here now, as a backup. YES with *name "" if there is nothing. */
- (BOOL)keepAs:(NSString *)why name:(NSString **)name error:(NSError **)error {
    *name = @"";
    NSURL *made = nil;
    if (_saves) {
        if (![_saves files].count) return YES;
        made = [_saves backUpInto:_backups device:_name why:why progress:nil error:error];
    } else {
        NSURL *kept = [self keptZip];
        if (![_is[@"head"][@"sum"] length] || ![kept checkResourceIsReachableAndReturnError:nil]) return YES;
        NSDateFormatter *f = [NSDateFormatter new];
        f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        f.dateFormat = @"yyyy-MM-dd HH.mm.ss";
        [fm() createDirectoryAtURL:_backups withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *base = [NSString stringWithFormat:@"%@ Saves %@", [why isEqual:daisyNotChosen] ? @"Not Chosen" : @"Earlier", [f stringFromDate:NSDate.date]];
        made = [_backups URLByAppendingPathComponent:[base stringByAppendingString:@".zip"]];
        for (int i = 2; [fm() fileExistsAtPath:made.path]; i++) made = [_backups URLByAppendingPathComponent:[NSString stringWithFormat:@"%@ %d.zip", base, i]];
        if (![fm() copyItemAtURL:kept toURL:made error:error]) made = nil;
    }
    if (!made) return NO;
    *name = made.lastPathComponent;
    if (![why isEqual:daisyBeforeSync]) return YES;
    /* The last three of these stay. What a person passed over stays until they delete it. */
    NSMutableArray<NSURL *> *old = [NSMutableArray array];
    for (NSURL *u in [fm() contentsOfDirectoryAtURL:_backups includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:nil]) {
        NSDictionary *i = [u.pathExtension.lowercaseString isEqual:@"zip"] ? daisy_save_info(u) : nil;
        if ([i[@"game"] isEqual:_ident] && (_saves ? [i[@"why"] isEqual:daisyBeforeSync] : [u.lastPathComponent hasPrefix:@"Earlier Saves "])) [old addObject:u];
    }
    [old sortUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
        return [[fm() attributesOfItemAtPath:b.path error:nil].fileCreationDate compare:[fm() attributesOfItemAtPath:a.path error:nil].fileCreationDate]; }];
    for (NSUInteger i = 3; i < old.count; i++) if (![old[i].lastPathComponent isEqual:*name]) [fm() removeItemAtURL:old[i] error:nil];
    return YES;
}
/* Puts a zip where the game, or the next device, finds it. What is here goes back if that fails. */
- (BOOL)place:(NSURL *)zip backup:(NSString *)name error:(NSError **)error {
    if (!_saves) {
        NSURL *new = [self own:@"Kept.new"];
        [fm() removeItemAtURL:new error:nil];
        if (![fm() copyItemAtURL:zip toURL:new error:error]) return NO;
        if (!rename(new.fileSystemRepresentation, [self keptZip].fileSystemRepresentation)) return YES;
        *error = fail(@"The saves could not be written.");
        return NO;
    }
    _is[@"taking"] = name;
    if (![self write]) { [_is removeObjectForKey:@"taking"]; *error = fail(@"The saves could not be written. There may be no space left."); return NO; }
    if ([_saves restore:zip error:error]) return YES;
    [self undo];
    return NO;
}
- (BOOL)take:(NSURL *)zip head:(NSDictionary *)theirs chosen:(BOOL)chosen error:(NSError **)error { @synchronized (self) {
    NSDictionary *info = daisy_save_info(zip);
    if (!daisy_saves_head(theirs) || ![theirs[@"sum"] length] || ![info[@"game"] isEqual:_ident]) { *error = fail(@"What came is not a copy of this game's saves."); return NO; }
    if (_saves && ![self readable]) { *error = fail(@"The game's folder there cannot be read."); return NO; }
    NSDictionary *mine = [self look];                       // the game may have written since the two compared
    DaisySaveIs is = daisy_saves_compare(mine, theirs);
    if (is == SavesSame && [mine[@"sum"] isEqual:theirs[@"sum"]]) { [self merge:theirs]; return YES; }
    if (is != SavesTheirs && !chosen) { *error = fail(@"The saves here changed too."); return NO; }
    NSString *name = nil;
    time_t began = time(NULL);
    BOOL lost = [mine[@"sum"] length] && !in(mine[@"v"], theirs[@"v"]);         // theirs was not played on from this one
    if (![self keepAs:lost ? daisyNotChosen : daisyBeforeSync name:&name error:error] || ![self place:zip backup:name error:error]) return NO;
    NSMutableDictionary *h = [theirs mutableCopy];
    h[@"past"] = most(most(theirs[@"past"], mine[@"past"]), mine[@"v"]);
    _is[@"head"] = h;
    _is[@"seen"] = _saves ? [self seenSince:began] : @{};
    [_is removeObjectForKey:@"taking"];
    [self write];
    fprintf(stderr, "Transplant sync: %s has the saves from %s%s\n", _ident.UTF8String, [theirs[@"on"] UTF8String], lost ? ", chosen over its own" : "");
    return YES;
} }
- (void)merge:(NSDictionary *)theirs { @synchronized (self) {
    if (!daisy_saves_head(theirs) || ![theirs[@"sum"] isEqual:_is[@"head"][@"sum"]] || ![theirs[@"sum"] length]) return;
    NSMutableDictionary *h = [_is[@"head"] mutableCopy];
    h[@"v"] = most(h[@"v"], theirs[@"v"]);
    h[@"past"] = most(h[@"past"], theirs[@"past"]);
    if ([h isEqual:_is[@"head"]]) return;
    _is[@"head"] = h;
    [self write];
} }
- (void)keepOver:(NSDictionary *)theirs { @synchronized (self) {
    if (!daisy_saves_head(theirs) || ![_is[@"head"][@"sum"] length]) return;
    NSMutableDictionary *h = [_is[@"head"] mutableCopy];
    h[@"past"] = most(h[@"past"], most(theirs[@"v"], theirs[@"past"]));
    _is[@"head"] = h;
    if (daisy_saves_compare(h, theirs) != SavesOurs) h[@"v"] = most(h[@"v"], @{_device: @([self next])});        // the other was once chosen over this one
    [self write];
} }
- (void)cleared { @synchronized (self) {
    if (!_saves) return;
    NSDictionary *files = [_saves files];                   // some that came with the game can stay
    NSMutableDictionary *h = [none() mutableCopy];
    h[@"past"] = most(_is[@"head"][@"past"], _is[@"head"][@"v"]);                   // a new game is not played on from these
    h[@"on"] = _name;
    _is[@"head"] = h;
    _is[@"seen"] = [self seen:files];
    [self write];
} }
- (BOOL)use:(NSURL *)backup error:(NSError **)error { @synchronized (self) {
    NSDictionary *info = daisy_save_info(backup);
    if (![info[@"game"] isEqual:_ident]) { *error = fail(@"This is not a backup of this game's saves."); return NO; }
    [self look];
    NSString *name = nil;
    if (![self keepAs:daisyNotChosen name:&name error:error] || ![self place:backup backup:name error:error]) return NO;
    [_is removeObjectForKey:@"taking"];
    if (_saves) { [self write]; [self look]; return YES; }
    /* Its contents are not read here, so its sum is of the zip: another one than any that a game's folder gives. */
    __block CC_SHA256_CTX x;
    CC_SHA256_Init(&x);
    NSData *d = [NSData dataWithContentsOfURL:backup options:NSDataReadingMappedIfSafe error:error];
    if (!d) return NO;
    [d enumerateByteRangesUsingBlock:^(const void *p, NSRange r, BOOL *stop) { (void)stop; CC_SHA256_Update(&x, p, (CC_LONG)r.length); }];
    uint8_t h[32];
    CC_SHA256_Final(h, &x);
    NSMutableString *s = [NSMutableString string];
    for (int i = 0; i < 32; i++) [s appendFormat:@"%02x", h[i]];
    [self now:info[@"files"] sum:s];
    [self write];
    return YES;
} }
@end
