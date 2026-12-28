#import "Saves.h"
#import "zip_stream.h"
#include <errno.h>
#include <fcntl.h>
#include <fts.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>
#include <zlib.h>

static NSString *const infoName = @"Transplant Save.json";
static NSFileManager *fm(void) { return NSFileManager.defaultManager; }
static NSError *fail(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static NSError *fail(NSString *format, ...) {
    va_list ap;
    va_start(ap, format);
    NSString *s = [[NSString alloc] initWithFormat:format arguments:ap];
    va_end(ap);
    return [NSError errorWithDomain:@"DaisySaves" code:1 userInfo:@{NSLocalizedDescriptionKey: s}];
}
/* What Transplant keeps beside a game's files: all that begins with a dot, but for a Mac game only these. */
static BOOL ours(NSString *top, BOOL mac) {
    if (![top hasPrefix:@"."]) return NO;
    if (!mac) return YES;
    for (NSString *p in @[@".daisy", @".transplant", @".restore-", @".DS_Store"]) if ([top hasPrefix:p]) return YES;
    return [top isEqual:@"."] || [top isEqual:@".."];
}
static NSString *fold(NSString *s) { return s.precomposedStringWithCanonicalMapping.lowercaseString; }
static BOOL program(NSString *path) { return [@[@"exe", @"dll", @"com", @"scr", @"dylib"] containsObject:path.pathExtension.lowercaseString]; }

// ---------------------------------------------------------------- the zip

static void w16(NSMutableData *d, unsigned v) { uint8_t b[] = {(uint8_t)v, (uint8_t)(v >> 8)}; [d appendBytes:b length:2]; }
static void w32(NSMutableData *d, uint32_t v) { w16(d, v & 0xffff); w16(d, v >> 16); }
static BOOL put(int fd, const void *p, size_t n) {
    for (const uint8_t *b = p; n;) {
        ssize_t w = write(fd, b, n);
        if (w < 0 && errno == EINTR) continue;
        if (w <= 0) return NO;
        b += w; n -= (size_t)w;
    }
    return YES;
}
typedef struct { uint32_t crc, packed, size, offset, when; int method; } part;
static uint32_t dosTime(time_t t) {
    struct tm m;
    localtime_r(&t, &m);
    if (m.tm_year < 80) return 1 << 21 | 1 << 16;
    return (uint32_t)((m.tm_year - 80) << 25 | (m.tm_mon + 1) << 21 | m.tm_mday << 16 | m.tm_hour << 11 | m.tm_min << 5 | m.tm_sec / 2);
}
/* What the local header and the directory both have. */
static void common(NSMutableData *d, const part *p, size_t name) {
    w16(d, 20); w16(d, 0x800); w16(d, (unsigned)p->method); w32(d, p->when);
    w32(d, p->crc); w32(d, p->packed); w32(d, p->size); w16(d, (unsigned)name); w16(d, 0);
}
static NSData *local(const part *p, NSData *name) {
    NSMutableData *d = [NSMutableData data];
    w32(d, 0x04034b50);
    common(d, p, name.length);
    [d appendData:name];
    return d;
}
/* Compresses in into out. NO with errno, or 0 for a file that is too large. more: NO to stop. */
static BOOL deflateInto(int out, int in, part *p, BOOL (^more)(size_t n)) {
    enum { N = 1 << 18 };
    NSMutableData *a = [NSMutableData dataWithLength:N], *b = [NSMutableData dataWithLength:N];
    z_stream s = {0};
    if (!a || !b || deflateInit2(&s, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY) != Z_OK) { errno = ENOMEM; return NO; }
    uint64_t size = 0, packed = 0;
    uLong crc = crc32(0, NULL, 0);
    BOOL ok = YES;
    int r = Z_OK;
    while (ok && r != Z_STREAM_END) {
        ssize_t n = read(in, a.mutableBytes, N);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 || !more((size_t)n)) { ok = NO; break; }
        crc = crc32(crc, a.bytes, (uInt)n);
        size += (uint64_t)n;
        s.next_in = a.mutableBytes; s.avail_in = (uInt)n;
        do {
            s.next_out = b.mutableBytes; s.avail_out = N;
            r = deflate(&s, n ? Z_NO_FLUSH : Z_FINISH);
            size_t got = N - s.avail_out;
            packed += got;
            if (size > UINT32_MAX - 1 || packed > UINT32_MAX - 1) { errno = EFBIG; ok = NO; break; }
            if (got && !put(out, b.bytes, got)) { ok = NO; break; }
        } while (!s.avail_out);
    }
    int e = errno;
    deflateEnd(&s);
    errno = e;
    p->crc = (uint32_t)crc; p->size = (uint32_t)size; p->packed = (uint32_t)packed; p->method = 8;
    return ok;
}

NSDictionary *daisy_save_info(NSURL *zip) {
    int fd = open(zip.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return nil;
    NSData *name = [infoName dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t h[30], own[64];
    uint32_t n = 0;
    NSMutableData *d = nil;
    if (pread(fd, h, 30, 0) == 30 && !memcmp(h, "PK\3\4", 4) && !h[8] && !h[9] && (NSUInteger)(h[26] | h[27] << 8) == name.length && !h[28] && !h[29] &&
        pread(fd, own, name.length, 30) == (ssize_t)name.length && !memcmp(own, name.bytes, name.length)) {
        n = h[22] | h[23] << 8 | h[24] << 16 | (uint32_t)h[25] << 24;
        if (n && n < 64u << 20) d = [NSMutableData dataWithLength:n];
    }
    if (d && pread(fd, d.mutableBytes, n, (off_t)(30 + name.length)) != (ssize_t)n) d = nil;
    close(fd);
    NSDictionary *info = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    BOOL good = [info isKindOfClass:NSDictionary.class] && [info[@"format"] isEqual:@1] && [info[@"game"] isKindOfClass:NSString.class] && [info[@"title"] isKindOfClass:NSString.class] &&
        [info[@"made"] isKindOfClass:NSNumber.class] && [info[@"files"] isKindOfClass:NSDictionary.class] && [info[@"device"] isKindOfClass:NSString.class];
    return good ? info : nil;
}

// ---------------------------------------------------------------- a game

/* iOS takes names apart into letters and accents when it makes files. Lists from the PC have them together. */
static NSString *whole(NSString *path) { return path.precomposedStringWithCanonicalMapping; }
static NSDictionary *byName(NSDictionary *d) {
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithCapacity:d.count];
    for (NSString *path in d) all[whole(path)] = d[path];
    return all;
}

@implementation DaisySaves { NSURL *_root; NSString *_ident, *_title; NSMutableDictionary<NSString *, NSNumber *> *_came; NSMutableDictionary<NSString *, NSDictionary *> *_listed; }     /* path, whole() -> size (_came) and the manifest's own row (_listed), of files that came apart from the package */
- (instancetype)initWithRoot:(NSURL *)root manifest:(NSURL *)manifest game:(NSString *)ident title:(NSString *)title {
    self = [super init];
    _root = root;
    _ident = ident;
    _title = title;
    NSDictionary *m = manifest ? [NSDictionary dictionaryWithContentsOfURL:manifest error:nil] : nil;
    _came = [NSMutableDictionary dictionary];
    _listed = [NSMutableDictionary dictionary];
    for (NSDictionary *f in m[@"files"]) { NSString *path = whole([@"data/" stringByAppendingString:f[@"path"]]); _came[path] = f[@"size"]; _listed[path] = f; }
    return self;
}
- (NSString *)under:(NSString *)rel { return [_root.path stringByAppendingPathComponent:rel]; }
- (NSString *)at:(NSString *)path { return [self under:path]; }
- (NSURL *)own:(NSString *)name { return [_root URLByAppendingPathComponent:name]; }

- (NSDictionary<NSString *, NSArray *> *)files {
    NSDictionary *seed = byName([NSDictionary dictionaryWithContentsOfURL:[self own:@".daisy-seed.plist"]]), *record = byName([NSDictionary dictionaryWithContentsOfURL:[self own:@".daisy-import.plist"]]);
    NSMutableDictionary *found = [NSMutableDictionary dictionary], *spelled = [NSMutableDictionary dictionary];
    const char *top = _root.fileSystemRepresentation;
    char *tops[] = {(char *)top, NULL};
    size_t skip = strlen(top);
    FTS *t = fts_open(tops, FTS_PHYSICAL | FTS_NOCHDIR, NULL);
    if (!t) return @{};
    for (FTSENT *e; (e = fts_read(t));) @autoreleasepool {
        const char *rel = e->fts_path + skip;
        while (*rel == '/') rel++;
        /* Transplant's own notes, and shaders it met, are at the top. The registry of a 64-bit game is in data. */
        if (e->fts_level == 1 && (ours(@(e->fts_name) ?: @".", _macGame) || !strcmp(e->fts_name, "learn"))) { if (e->fts_info == FTS_D) fts_set(t, e, FTS_SKIP); continue; }
        if (e->fts_level == 1 && !strcmp(e->fts_name, "pipelines.cache")) continue;
        if (e->fts_info == FTS_D && (!strcasecmp(rel, "TEMP") || !strcasecmp(rel, "drive_c/TEMP") || !strcmp(rel, "Library/Caches"))) { fts_set(t, e, FTS_SKIP); continue; }
        if (e->fts_info != FTS_F || !*rel) continue;
        NSString *path = @(rel);
        if (!path || program(path) || [path hasSuffix:@".daisy-tmp"] || [path hasSuffix:@".daisy-zip"] || [path hasSuffix:@".w64tmp"] || [path.lastPathComponent isEqual:@".DS_Store"]) continue;
        const struct stat *st = e->fts_statp;
        NSArray *is = @[@((long long)st->st_size), @((long long)st->st_mtimespec.tv_sec), @((long long)st->st_mtimespec.tv_nsec)];
        if ([path hasPrefix:@"data/"]) {
            NSString *name = whole(path), *inside = [name substringFromIndex:5];
            NSArray *put = record[inside], *copied = seed[inside];
            if ([is isEqual:copied] || (put.count == 4 && [is isEqual:[put subarrayWithRange:NSMakeRange(1, 3)]])) continue;
            if (_came[name] && ((!put && !copied && [_came[name] isEqual:is[0]]) || daisy_zip_placeholder(e->fts_path, NULL))) continue;
        }
        NSString *key = fold(path), *other = spelled[key];      // two spellings of one Windows name: the game reads one, most likely the later
        if (!daisy_zip_name(path)) { fprintf(stderr, "Transplant saves: left out %s, a name that is too long\n", rel); continue; }
        if (other && [found[other][1] longLongValue] >= [is[1] longLongValue]) continue;
        if (other) [found removeObjectForKey:other];
        spelled[key] = path;
        found[path] = @[is[0], is[1]];
    }
    fts_close(t);
    return found;
}

- (NSURL *)backUpInto:(NSURL *)folder device:(NSString *)device why:(NSString *)why progress:(DaisyProgress)progress error:(NSError **)error {
    NSDictionary<NSString *, NSArray *> *files = [self files];
    if (!files.count) { *error = fail(@"%@ has not saved anything yet.", _title); return nil; }
    if (files.count > 60000) { *error = fail(@"%@ made too many files for one backup.", _title); return nil; }
    if (![fm() createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:error]) return nil;
    unsigned long long total = 0;
    for (NSArray *f in files.allValues) total += [f[0] unsignedLongLongValue];
    NSNumber *room = nil;
    [folder getResourceValue:&room forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
    if (room.longLongValue > 0 && room.unsignedLongLongValue < total + (100ull << 20)) { *error = fail(@"There is not enough space for a backup."); return nil; }

    NSURL *temp = [folder URLByAppendingPathComponent:[@".new-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    int out = open(temp.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0644);
    if (out < 0) { *error = fail(@"The backup could not be written: %s", strerror(errno)); return nil; }
    time_t now = time(NULL);
    NSMutableDictionary *info = [@{@"format": @1, @"game": _ident, @"title": _title, @"made": @((long long)now), @"device": device ?: @"", @"files": files} mutableCopy];
    if (why) info[@"why"] = why;
    NSData *json = [NSJSONSerialization dataWithJSONObject:info options:NSJSONWritingSortedKeys error:nil];
    NSMutableData *directory = [NSMutableData data];
    __block unsigned long long done = 0;
    NSError *bad = nil;
    unsigned count = 0;
    void (^list)(const part *, NSData *) = ^(const part *p, NSData *name) {
        w32(directory, 0x02014b50); w16(directory, 20);
        common(directory, p, name.length);
        w16(directory, 0); w16(directory, 0); w16(directory, 0); w32(directory, 0); w32(directory, p->offset);
        [directory appendData:name];
    };
    NSData *first = [infoName dataUsingEncoding:NSUTF8StringEncoding];
    part p = {.crc = (uint32_t)crc32(crc32(0, NULL, 0), json.bytes, (uInt)json.length), .packed = (uint32_t)json.length, .size = (uint32_t)json.length, .when = dosTime(now)};
    NSData *head = local(&p, first);
    if (!put(out, head.bytes, head.length) || !put(out, json.bytes, json.length)) bad = fail(@"The backup could not be written: %s", strerror(errno));
    list(&p, first);
    count++;
    for (NSString *path in [files.allKeys sortedArrayUsingSelector:@selector(compare:)]) @autoreleasepool {
        if (bad) break;
        NSData *name = [path dataUsingEncoding:NSUTF8StringEncoding];
        off_t at = lseek(out, 0, SEEK_CUR);
        int in = open([self under:path].fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        if (in < 0) { bad = fail(@"%@ could not be read: %s", path.lastPathComponent, strerror(errno)); break; }
        p = (part){.offset = (uint32_t)at, .when = dosTime([files[path][1] longLongValue]), .method = 8};
        head = local(&p, name);
        __block BOOL go = YES;
        errno = 0;
        BOOL ok = at < UINT32_MAX && put(out, head.bytes, head.length) && deflateInto(out, in, &p, ^BOOL(size_t n) { done += n; return go = !progress || progress(path.lastPathComponent, done, total); });
        int why = at >= UINT32_MAX ? EFBIG : errno;
        close(in);
        if (ok) { head = local(&p, name); ok = pwrite(out, head.bytes, head.length, at) == (ssize_t)head.length; why = errno; }
        if (!ok) bad = !go ? [NSError errorWithDomain:@"DaisyImport" code:NSUserCancelledError userInfo:@{NSLocalizedDescriptionKey: @"Canceled."}] :
            why == EFBIG ? fail(@"What %@ wrote is larger than 4 GB, which is too much for one backup.", _title) : fail(@"The backup could not be written: %s", strerror(why));
        list(&p, name);
        count++;
    }
    off_t at = lseek(out, 0, SEEK_CUR);
    if (!bad && at + (off_t)directory.length >= UINT32_MAX) bad = fail(@"What %@ wrote is larger than 4 GB, which is too much for one backup.", _title);
    if (!bad) {
        uint32_t size = (uint32_t)directory.length;
        w32(directory, 0x06054b50); w16(directory, 0); w16(directory, 0); w16(directory, count); w16(directory, count); w32(directory, size); w32(directory, (uint32_t)at); w16(directory, 0);
        if (!put(out, directory.bytes, directory.length) || fsync(out)) bad = fail(@"The backup could not be written: %s", strerror(errno));
    }
    if (close(out) && !bad) bad = fail(@"The backup could not be written: %s", strerror(errno));
    NSURL *to = nil;
    if (!bad) {
        NSDateFormatter *f = [NSDateFormatter new];
        f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        f.dateFormat = @"yyyy-MM-dd HH.mm.ss";
        NSString *title = [[_title componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/\\:*?\"<>|"]] componentsJoinedByString:@""];
        if (!title.length || [title hasPrefix:@"."]) title = @"Game";
        NSString *base = [NSString stringWithFormat:@"%@ Saves %@", title, [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:now]]];
        to = [folder URLByAppendingPathComponent:[base stringByAppendingString:@".zip"]];
        for (int i = 2; [fm() fileExistsAtPath:to.path]; i++) to = [folder URLByAppendingPathComponent:[NSString stringWithFormat:@"%@ %d.zip", base, i]];
        if (rename(temp.fileSystemRepresentation, to.fileSystemRepresentation)) bad = fail(@"The backup could not be written: %s", strerror(errno));
    }
    if (bad) { unlink(temp.fileSystemRepresentation); *error = bad; return nil; }
    fprintf(stderr, "Transplant saves: %s backed up, %lu files, %llu bytes\n", _ident.UTF8String, (unsigned long)files.count, total);
    return to;
}

/* Folders and files get just the name in the backup. NSFileManager would take its accents apart, and the game would find the name so. */
static BOOL folders(NSString *path) {
    if (!mkdir(path.UTF8String, 0755) || errno == EEXIST) return YES;
    return errno == ENOENT && path.length > 1 && folders(path.stringByDeletingLastPathComponent) && (!mkdir(path.UTF8String, 0755) || errno == EEXIST);
}
/* A path of a backup as it is spelled here: iOS tells Save from save, Windows and the game do not. */
- (NSString *)spelled:(NSString *)path listings:(NSMutableDictionary<NSString *, NSDictionary *> *)listings {
    NSString *at = @"";
    for (NSString *one in path.pathComponents) {
        NSDictionary *here = listings[at];
        if (!here) {
            NSMutableDictionary *all = [NSMutableDictionary dictionary];
            for (NSString *n in [fm() contentsOfDirectoryAtPath:[self under:at] error:nil]) all[fold(n)] = n;
            listings[at] = here = all;
        }
        at = [at stringByAppendingPathComponent:[here[one] ? one : here[fold(one)] ?: one copy]];
    }
    return at;
}
- (BOOL)restore:(NSURL *)zip error:(NSError **)error {
    NSURL *temp = [_root URLByAppendingPathComponent:[@".restore-" stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
    for (NSString *n in [fm() contentsOfDirectoryAtPath:_root.path error:nil]) if ([n hasPrefix:@".restore-"]) [fm() removeItemAtURL:[self own:n] error:nil];     // of one that was cut off
    BOOL ok = [self restore:zip through:temp error:error];
    [fm() removeItemAtURL:temp error:nil];
    fprintf(stderr, "Transplant saves: %s %s\n", _ident.UTF8String, ok ? "restored from a backup" : "not restored");
    return ok;
}
- (BOOL)restore:(NSURL *)zip through:(NSURL *)temp error:(NSError **)outError {
    NSError *problem = nil, *__strong *error = &problem;        // strong: the loops empty their pools before the caller reads it
    BOOL ok = [self put:zip through:temp error:error];
    if (!ok) *outError = problem;
    return ok;
}
- (BOOL)put:(NSURL *)zip through:(NSURL *)temp error:(NSError *__strong *)error {
    NSDictionary *info = daisy_save_info(zip);
    if (!info) { *error = fail(@"%@ is not a backup that Transplant made.", zip.lastPathComponent); return NO; }
    if (![info[@"game"] isEqual:_ident]) { *error = fail(@"This is a backup of %@, not of %@.", info[@"title"], _title); return NO; }
    unsigned long long total = 0;
    for (NSArray *f in [info[@"files"] allValues]) {
        if (![f isKindOfClass:NSArray.class] || f.count != 2 || ![f[0] isKindOfClass:NSNumber.class] || ![f[1] isKindOfClass:NSNumber.class]) { *error = fail(@"The backup is damaged."); return NO; }
        total += [f[0] unsignedLongLongValue];
    }
    NSError *e = nil;
    if (![fm() createDirectoryAtURL:temp withIntermediateDirectories:YES attributes:nil error:&e]) { *error = e; return NO; }
    NSNumber *room = nil;
    [temp getResourceValue:&room forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
    if (room.longLongValue > 0 && room.unsignedLongLongValue < total + (100ull << 20)) { *error = fail(@"There is not enough space to restore this backup."); return NO; }
    int fd = open(zip.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (fd < 0) { *error = fail(@"The backup could not be opened: %s", strerror(errno)); return NO; }
    BOOL unpacked = daisy_unpack_game(fd, temp, &e);
    close(fd);
    if (!unpacked) { *error = e; return NO; }

    /* path in the backup -> path here */
    NSMutableDictionary<NSString *, NSString *> *moves = [NSMutableDictionary dictionary];
    NSMutableDictionary *listings = [NSMutableDictionary dictionary];
    for (NSString *path in info[@"files"]) @autoreleasepool {
        NSString *top = path.pathComponents.firstObject;
        struct stat st;
        if (!daisy_zip_name(path) || program(path) || ours(top, _macGame)) continue;
        if (lstat([temp.path stringByAppendingPathComponent:path].fileSystemRepresentation, &st) || !S_ISREG(st.st_mode) || st.st_size != [info[@"files"][path][0] longLongValue]) {
            *error = fail(@"The backup is damaged: %@ is not all there.", path.lastPathComponent);
            return NO;
        }
        moves[path] = [self spelled:path listings:listings];
    }
    if (!moves.count) { *error = fail(@"There are no saves in this backup."); return NO; }
    /* What was written since goes, so that the game finds just what is in the backup. */
    NSSet *stay = [NSSet setWithArray:moves.allValues];
    if (![self removeExcept:stay originals:NO error:error]) return NO;
    NSMutableArray<NSString *> *back = [NSMutableArray array];
    BOOL ok = [self put:moves of:info from:temp back:back error:error];
    NSError *unmarked = [self mark:back];                       // also those that came before a failure
    if (ok && unmarked) *error = unmarked;
    return ok && !unmarked;
}
/* back: the paths here that have their file again. */
- (BOOL)put:(NSDictionary<NSString *, NSString *> *)moves of:(NSDictionary *)info from:(NSURL *)temp back:(NSMutableArray<NSString *> *)back error:(NSError *__strong *)error {
    for (NSString *path in moves) @autoreleasepool {
        NSString *to = [self under:moves[path]];
        const char *from = [temp.path stringByAppendingPathComponent:path].fileSystemRepresentation;
        time_t when = (time_t)[info[@"files"][path][1] longLongValue];
        /* Games sort saves by the time. The odd microsecond tells it from a file of the game's: the records have those of a zip, which
         * are whole seconds, and one of the same size and second would pass for it. */
        struct timeval times[] = {{.tv_sec = when, .tv_usec = 1}, {.tv_sec = when, .tv_usec = 1}};
        chmod(from, 0644);
        utimes(from, times);
#ifdef DAISY_SAVES_TEST                                     // tests/ios/test_save_sync.py: the app ends, or the disk fails, after the first file
        static int put;
        if (put++ && getenv("DAISY_SAVES_TEST_DIE")) _exit(9);
        if (put > 1 && getenv("DAISY_SAVES_TEST_FAIL")) { unsetenv("DAISY_SAVES_TEST_FAIL"); *error = fail(@"The disk failed"); return NO; }
#endif
        if (!folders(to.stringByDeletingLastPathComponent) || rename(from, to.UTF8String)) { *error = fail(@"%@ could not be put back: %s", path.lastPathComponent, strerror(errno)); return NO; }
        [back addObject:moves[path]];
    }
    return YES;
}
/* A file that came with the game loses its row in the record when the player deletes it with the saves (removeExcept:). Without one,
 * the next start takes a file that a backup put there for a damaged one and puts the game's own in its place (ios/game_import.m). So it
 * gets a row that never fits what is there: the player's. */
- (NSError *)mark:(NSArray<NSString *> *)back {
    NSURL *at = [self own:@".daisy-import.plist"];
    NSMutableDictionary *record = [NSMutableDictionary dictionaryWithContentsOfURL:at];
    if (!record) return nil;
    BOOL more = NO;
    for (NSString *path in back) {
        NSDictionary *f = _listed[whole(path)];
        if (!f[@"sha256"] || record[f[@"path"]]) continue;
        record[f[@"path"]] = @[f[@"sha256"], f[@"size"], @0, @-1];
        more = YES;
    }
    if (!more) return nil;
    NSError *e = nil;
    NSData *d = [NSPropertyListSerialization dataWithPropertyList:record format:NSPropertyListBinaryFormat_v1_0 options:0 error:&e];
    return [d writeToURL:at options:NSDataWritingAtomic error:&e] ? nil : e ?: fail(@"What was put back could not be noted.");
}

- (BOOL)removeExcept:(NSSet *)stay originals:(BOOL)originals error:(NSError *__strong *)error {
    NSMutableDictionary *record = originals ? [NSMutableDictionary dictionaryWithContentsOfURL:[self own:@".daisy-import.plist"]] : nil;
    NSMutableSet *folders = [NSMutableSet set];
    for (NSString *path in [self files]) @autoreleasepool {
        if ([stay containsObject:path] || (_came[whole(path)] && !originals)) continue;
        if (unlink([self under:path].fileSystemRepresentation) && errno != ENOENT) { *error = fail(@"%@ could not be removed: %s", path.lastPathComponent, strerror(errno)); return NO; }
        if (_came[whole(path)]) for (NSString *key in record.allKeys) if ([whole(key) isEqual:whole([path substringFromIndex:5])]) [record removeObjectForKey:key];
        for (NSString *up = path.stringByDeletingLastPathComponent; up.length && ![up isEqual:@"data"]; up = up.stringByDeletingLastPathComponent) [folders addObject:up];
    }
    /* Longest first, and only empty ones go. */
    for (NSString *f in [folders.allObjects sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) { return [@(b.length) compare:@(a.length)]; }]) rmdir([self under:f].fileSystemRepresentation);
    NSError *e = nil;
    if (record && ![[NSPropertyListSerialization dataWithPropertyList:record format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil] writeToURL:[self own:@".daisy-import.plist"] options:NSDataWritingAtomic error:&e]) { *error = e; return NO; }
    [fm() removeItemAtURL:[self own:@".daisy-seeded"] error:nil];       // files of the package that went are there again at the next start
    return YES;
}
- (BOOL)removeWithOriginals:(BOOL)originals error:(NSError **)error {
    NSError *problem = nil;
    BOOL ok = [self removeExcept:NSSet.set originals:originals error:&problem];
    if (!ok) *error = problem;
    fprintf(stderr, "Transplant saves: %s %s\n", _ident.UTF8String, ok ? "deleted" : "not all deleted");
    return ok;
}
@end

BOOL daisy_zip_folder(NSURL *folder, NSURL *zip, NSSet<NSString *> *without, BOOL (^more)(unsigned long long), NSError **error) {
    NSString *top = folder.URLByResolvingSymlinksInPath.path;
    NSMutableArray<NSString *> *all = [NSMutableArray array];
    NSDirectoryEnumerator *walk = [fm() enumeratorAtPath:top];
    for (NSString *n in walk) if ([walk.fileAttributes[NSFileType] isEqual:NSFileTypeRegular] && ![without containsObject:n]) [all addObject:n];
    [fm() removeItemAtURL:zip error:nil];
    int out = open(zip.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0644);
    if (out < 0 || !all.count || all.count > 60000) { *error = fail(@"The game could not be prepared: %s", out < 0 ? strerror(errno) : "its files cannot be read"); if (out >= 0) close(out); return NO; }
    NSMutableData *directory = [NSMutableData data];
    __block unsigned long long done = 0;
    __block BOOL go = YES;
    NSError *bad = nil;
    for (NSString *path in [all sortedArrayUsingSelector:@selector(compare:)]) @autoreleasepool {
        NSData *name = [path.precomposedStringWithCanonicalMapping dataUsingEncoding:NSUTF8StringEncoding];
        off_t at = lseek(out, 0, SEEK_CUR);
        int in = open([top stringByAppendingPathComponent:path].fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        part p = {.offset = (uint32_t)at, .when = 1 << 21 | 1 << 16, .method = 8};       // one date for all: a file has another each time it is unpacked
        NSData *head = local(&p, name);
        errno = 0;
        BOOL ok = in >= 0 && at < UINT32_MAX && put(out, head.bytes, head.length) && deflateInto(out, in, &p, ^BOOL(size_t n) { done += n; return go = !more || more(done); });
        if (ok) { head = local(&p, name); ok = pwrite(out, head.bytes, head.length, at) == (ssize_t)head.length; }
        int why = at >= UINT32_MAX ? EFBIG : errno;
        if (in >= 0) close(in);
        if (!ok) { bad = !go ? [NSError errorWithDomain:@"DaisyImport" code:NSUserCancelledError userInfo:@{NSLocalizedDescriptionKey: @"Canceled."}] : why == EFBIG ? fail(@"The game is larger than 4 GB, which is too much to send from here.") : fail(@"The game could not be prepared: %s", strerror(why)); break; }
        w32(directory, 0x02014b50); w16(directory, 20);
        common(directory, &p, name.length);
        w16(directory, 0); w16(directory, 0); w16(directory, 0); w32(directory, 0); w32(directory, p.offset);
        [directory appendData:name];
    }
    off_t at = lseek(out, 0, SEEK_CUR);
    if (!bad && at + (off_t)directory.length >= UINT32_MAX) bad = fail(@"The game is larger than 4 GB, which is too much to send from here.");
    if (!bad) {
        uint32_t size = (uint32_t)directory.length;
        w32(directory, 0x06054b50); w16(directory, 0); w16(directory, 0); w16(directory, (unsigned)all.count); w16(directory, (unsigned)all.count); w32(directory, size); w32(directory, (uint32_t)at); w16(directory, 0);
        if (!put(out, directory.bytes, directory.length)) bad = fail(@"The game could not be prepared: %s", strerror(errno));
    }
    if (close(out) && !bad) bad = fail(@"The game could not be prepared: %s", strerror(errno));
    if (bad) { [fm() removeItemAtURL:zip error:nil]; *error = bad; }
    return !bad;
}
