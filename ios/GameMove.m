#import "GameMove.h"
#import "GameSource.h"
#include <CommonCrypto/CommonDigest.h>
#include <copyfile.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

enum { PIECE = 4 << 20 };
static const unsigned long long spare = 256ull << 20;
static NSFileManager *fm(void) { return NSFileManager.defaultManager; }
static NSURL *documents(void) { return [fm() URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject; }
static NSURL *journalIn(NSURL *root) { return [root URLByAppendingPathComponent:@".daisy-move.plist"]; }
static NSString *inWords(unsigned long long n) { return [NSByteCountFormatter stringFromByteCount:(long long)n countStyle:NSByteCountFormatterCountStyleFile]; }
static NSError *fail(NSInteger code, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);
static NSError *fail(NSInteger code, NSString *format, ...) {
    va_list ap;
    va_start(ap, format);
    NSString *s = [[NSString alloc] initWithFormat:format arguments:ap];
    va_end(ap);
    return [NSError errorWithDomain:@"DaisyImport" code:code userInfo:@{NSLocalizedDescriptionKey: s}];
}
static NSError *stopped(void) { return fail(NSUserCancelledError, @"Stopped. The game's files are where they were."); }
static NSError *wentWrong(int e, NSURL *folder) {
    NSString *drive = nil;
    [folder getResourceValue:&drive forKey:NSURLVolumeLocalizedNameKey error:nil];
    if (e == ENOSPC) return fail(5, @"There is not enough space. The game's files are where they were.");
    if (e == EFBIG) return fail(5, @"This drive cannot hold files this large. Format it as APFS or exFAT.");
    if (e == EACCES || e == EPERM || e == EROFS) return fail(6, @"Transplant cannot write there. Choose another folder.");
    return fail(6, @"%@ was disconnected or could not be read. The game's files are where they were.", drive ?: @"The drive");
}
/* For tests: ends as a crash or an empty battery would. */
static void dieAt(const char *point) { const char *w = getenv("DAISY_TEST_DIE"); if (w && !strcmp(w, point)) _exit(9); }

static NSString *hex(const unsigned char *d) {
    NSMutableString *s = [NSMutableString string];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [s appendFormat:@"%02x", d[i]];
    return s;
}
/* Reads n bytes from off on, past what is still in memory. sink may be nil. Returns the SHA-256, or nil with errno. */
static NSString *readRange(int fd, uint64_t off, uint64_t n, BOOL (^sink)(const void *, size_t), uint32_t *crc) {
    CC_SHA256_CTX sha;
    CC_SHA256_Init(&sha);
    void *room = NULL;
    if (posix_memalign(&room, (size_t)getpagesize(), PIECE)) { errno = ENOMEM; return nil; }
    uLong sum = crc32(0, NULL, 0);
    fcntl(fd, F_NOCACHE, 1);
    while (n) {
        ssize_t got = pread(fd, room, (size_t)MIN(n, (uint64_t)PIECE), (off_t)off);
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) { if (!got) errno = EIO; break; }
        CC_SHA256_Update(&sha, room, (CC_LONG)got);
        if (crc) sum = crc32(sum, room, (uInt)got);
        if (sink && !sink(room, (size_t)got)) break;
        off += (uint64_t)got; n -= (uint64_t)got;
    }
    int e = errno;
    free(room);
    errno = e;
    if (n) return nil;
    if (crc) *crc = (uint32_t)sum;
    unsigned char d[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(d, &sha);
    return hex(d);
}
static BOOL writeAt(int fd, const void *bytes, size_t n, uint64_t off) {
    for (const uint8_t *p = bytes; n;) {
        ssize_t w = pwrite(fd, p, n, (off_t)off);
        if (w < 0 && errno == EINTR) continue;
        if (w <= 0) return NO;
        p += w; off += (uint64_t)w; n -= (size_t)w;
    }
    return YES;
}

/* ---- a folder that is found again after the drive was away ---- */
static NSDictionary *noteOf(NSURL *folder, NSError **error) {
    if ([folder.URLByResolvingSymlinksInPath.path isEqual:documents().URLByResolvingSymlinksInPath.path]) return @{@"local": @YES};
    NSData *b = [DaisyGameSource bookmarkOfFolder:folder error:error];
    return b ? @{@"folder": b} : nil;
}
/* Runs work with the folder in reach. NO if it is not there. */
static BOOL inFolder(NSDictionary *note, void (^work)(NSURL *folder)) {
    if (note[@"local"]) { work(documents()); return YES; }
    BOOL scoped = NO;
    NSURL *u = [DaisyGameSource folderOfBookmark:note[@"folder"] scoped:&scoped];
    if (!u) return NO;
    work(u);
    if (scoped) [u stopAccessingSecurityScopedResource];
    return YES;
}

/* ---- a zip with files as they are, which any zip program opens and the game reads from ---- */
static void add16(NSMutableData *d, uint16_t v) { [d appendBytes:&v length:2]; }
static void add32(NSMutableData *d, uint32_t v) { [d appendBytes:&v length:4]; }
static void add64(NSMutableData *d, uint64_t v) { [d appendBytes:&v length:8]; }
static NSData *header(NSData *name, uint32_t crc, uint64_t size, uint64_t at, BOOL central) {
    NSMutableData *d = [NSMutableData data];
    add32(d, central ? 0x02014b50 : 0x04034b50);
    if (central) add16(d, 45);
    add16(d, 45); add16(d, 0x800); add16(d, 0);                 // ZIP64, a name in UTF-8, stored
    add16(d, 0); add16(d, 0x21);                                // 1980. The game's list has the dates
    add32(d, crc); add32(d, 0xffffffff); add32(d, 0xffffffff);
    add16(d, (uint16_t)name.length); add16(d, central ? 28 : 20);
    if (central) { add16(d, 0); add16(d, 0); add16(d, 0); add32(d, 0); add32(d, 0xffffffff); }
    [d appendData:name];
    add16(d, 1); add16(d, central ? 24 : 16); add64(d, size); add64(d, size);
    if (central) add64(d, at);
    return d;
}
/* Files that changed since they were installed are left out, and stay on the device. *count: those that are in it. */
static NSError *zipInto(int out, NSURL *folder, NSURL *data, NSArray<NSDictionary *> *files, DaisyProgress progress, NSUInteger *count) {
    __block unsigned long long done = 0;
    unsigned long long total = 0;
    for (NSDictionary *f in files) total += 2 * [f[@"size"] unsignedLongLongValue];
    NSMutableData *directory = [NSMutableData data];
    NSMutableArray *made = [NSMutableArray array];
    uint64_t at = 0;
    for (NSDictionary *f in files) @autoreleasepool {
        NSString *path = f[@"path"];
        uint64_t size = [f[@"size"] unsignedLongLongValue], before = done;
        NSData *name = [path dataUsingEncoding:NSUTF8StringEncoding];
        uint64_t start = at + header(name, 0, size, at, NO).length;
        __block uint64_t to = start;
        __block int bad = 0;
        __block BOOL go = YES;
        uint32_t crc = 0;
        int in = open([data URLByAppendingPathComponent:path].fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
        if (in < 0) return fail(6, @"%@ could not be read.", path);
        NSString *sum = readRange(in, 0, size, ^BOOL(const void *b, size_t n) {
            if (!writeAt(out, b, n, to)) { bad = errno; return NO; }
            to += n; done += n;
            return go = !progress || progress(path.lastPathComponent, done, total);
        }, &crc);
        close(in);
        if (!go) return stopped();
        if (bad) return wentWrong(bad, folder);
        dieAt("copying");
        if (![sum isEqual:f[@"sha256"]]) { done = before + size; total -= size; continue; }       // the next one is written over it
        if (!writeAt(out, header(name, crc, size, at, NO).bytes, (size_t)(start - at), at)) return wentWrong(errno, folder);
        [directory appendData:header(name, crc, size, at, YES)];
        [made addObject:@[f, @(start)]];
        at = start + size;
    }
    *count = made.count;
    if (!made.count) return nil;
    NSMutableData *end = [NSMutableData data];
    uint64_t length = directory.length, n = made.count;
    add32(end, 0x06064b50); add64(end, 44); add16(end, 45); add16(end, 45); add32(end, 0); add32(end, 0);
    add64(end, n); add64(end, n); add64(end, length); add64(end, at);
    add32(end, 0x07064b50); add32(end, 0); add64(end, at + length); add32(end, 1);
    add32(end, 0x06054b50); add16(end, 0); add16(end, 0); add16(end, 0xffff); add16(end, 0xffff); add32(end, 0xffffffff); add32(end, 0xffffffff); add16(end, 0);
    if (ftruncate(out, (off_t)at) || !writeAt(out, directory.bytes, directory.length, at) || !writeAt(out, end.bytes, end.length, at + length)) return wentWrong(errno, folder);
    if (fcntl(out, F_FULLFSYNC) && fsync(out)) return wentWrong(errno, folder);
    for (NSArray *m in made) @autoreleasepool {
        NSDictionary *f = m[0];
        __block BOOL go = YES;
        NSString *sum = readRange(out, [m[1] unsignedLongLongValue], [f[@"size"] unsignedLongLongValue], ^BOOL(const void *b, size_t k) {
            (void)b; done += k;
            return go = !progress || progress([@"Checking " stringByAppendingString:[f[@"path"] lastPathComponent]], MIN(done, total), total);
        }, NULL);
        if (!go) return stopped();
        if (!sum) return wentWrong(errno, folder);
        if (![sum isEqual:f[@"sha256"]]) return fail(7, @"The copy of %@ is not the same as the original. The drive may be failing. The game's files are where they were.", [f[@"path"] lastPathComponent]);
    }
    return nil;
}
static NSError *copyInto(int out, NSURL *folder, NSURL *from, DaisyProgress progress) {
    int in = open(from.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    struct stat was, is;
    if (in < 0 || fstat(in, &was)) { if (in >= 0) close(in); return fail(6, @"%@ could not be read.", from.lastPathComponent); }
    uint64_t size = (uint64_t)was.st_size;
    __block uint64_t done = 0;
    __block int bad = 0;
    __block BOOL go = YES;
    NSString *sum = readRange(in, 0, size, ^BOOL(const void *b, size_t n) {
        if (!writeAt(out, b, n, done)) { bad = errno; return NO; }
        done += n;
        dieAt("copying");
        return go = !progress || progress(from.lastPathComponent, done, 2 * size);
    }, NULL);
    int e = errno;
    BOOL same = !fstat(in, &is) && is.st_size == was.st_size && is.st_mtimespec.tv_sec == was.st_mtimespec.tv_sec && is.st_mtimespec.tv_nsec == was.st_mtimespec.tv_nsec;
    close(in);
    if (!go) return stopped();
    if (bad || !sum) return wentWrong(bad ?: e, bad ? folder : from);
    if (!same) return fail(6, @"%@ changed while it was copied. Try again.", from.lastPathComponent);
    if (fcntl(out, F_FULLFSYNC) && fsync(out)) return wentWrong(errno, folder);
    NSString *again = readRange(out, 0, size, ^BOOL(const void *b, size_t n) {
        (void)b; done += n;
        return go = !progress || progress([@"Checking " stringByAppendingString:from.lastPathComponent], done, 2 * size);
    }, NULL);
    if (!go) return stopped();
    if (!again) return wentWrong(errno, folder);
    return [again isEqual:sum] ? nil : fail(7, @"The copy is not the same as the original. The drive may be failing. The game's files are where they were.");
}

static NSError *noRoom(NSURL *folder, unsigned long long size, BOOL local) {
    NSNumber *room = nil, *most = nil;
    NSString *drive = nil;
    [folder removeAllCachedResourceValues];
    if (local) [folder getResourceValue:&room forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
    if (room.longLongValue <= 0) [folder getResourceValue:&room forKey:NSURLVolumeAvailableCapacityKey error:nil];        // a drive has only this
    [folder getResourceValue:&most forKey:NSURLVolumeMaximumFileSizeKey error:nil];
    [folder getResourceValue:&drive forKey:NSURLVolumeLocalizedNameKey error:nil];
    if (local) drive = nil;
    if (most && most.unsignedLongLongValue && size > most.unsignedLongLongValue) return fail(5, @"%@ cannot hold files of 4 GB. Format it as APFS or exFAT.", drive ?: @"This folder");
    if (room && room.unsignedLongLongValue < size + spare) return fail(5, @"There is not enough space%@. The files take %@, and %@ is free.", drive ? [@" on " stringByAppendingString:drive] : @"", inWords(size), inWords(room.unsignedLongLongValue));
    return nil;
}

unsigned long long daisy_files_movable(NSURL *root, NSURL *manifest) {
    DaisyGameFiles *files = [[DaisyGameFiles alloc] initWithManifest:manifest root:root];
    if ([files usesZip]) {
        NSNumber *n = nil;
        [[[[DaisyGameSource alloc] initWithRoot:root] open] getResourceValue:&n forKey:NSURLFileSizeKey error:nil];
        return n.unsignedLongLongValue;
    }
    unsigned long long total = 0;
    for (NSDictionary *f in files.movable) total += [f[@"size"] unsignedLongLongValue];
    return total;
}

/* What the journal says the old files were. Returns NO if that has to wait for a drive. */
static BOOL removeOld(NSURL *root, NSURL *manifest, NSDictionary *j, NSString **stayed) {
    DaisyGameSource *source = [[DaisyGameSource alloc] initWithRoot:root];
    NSURL *now = [source open];
    if (!now) return NO;                                      // never the old one before the new one is seen
    if ([j[@"unpacked"] boolValue]) {
        DaisyGameFiles *files = [[DaisyGameFiles alloc] initWithManifest:manifest root:root];
        files.streaming = YES;
        BOOL ok = [files importFrom:now progress:nil error:nil];
        [files unmount];
        return ok;
    }
    NSString *old = j[@"oldName"];
    if ([j[@"shared"] boolValue] || !old) return YES;
    __block BOOL gone = NO;
    BOOL there = inFolder(j[@"oldFolder"], ^(NSURL *folder) {
        NSURL *u = [folder URLByAppendingPathComponent:old];
        NSDictionary *a = [fm() attributesOfItemAtPath:u.path error:nil];
        gone = !a || ([u.URLByResolvingSymlinksInPath.path isEqual:now.URLByResolvingSymlinksInPath.path]);
        if (!gone && [@(a.fileSize) isEqual:j[@"size"]]) gone = [fm() removeItemAtURL:u error:nil];       // another file with its name stays
    });
    if (!there) {
        if (j[@"oldFolder"]) return NO;
        /* A zip that was picked by itself: its folder is out of reach, and the system may still let it go. */
        DaisyGameSource *was = [[DaisyGameSource alloc] initWithSaved:j[@"was"]];
        NSURL *u = [was open];
        if (!u) return NO;
        gone = [fm() removeItemAtURL:u error:nil];
    }
    if (!gone && stayed) *stayed = old;
    return YES;
}

/* One at a time: the library looks at a game's files on more than one thread. */
static void settle(NSURL *root, NSURL *manifest) {
    NSDictionary *j = [NSDictionary dictionaryWithContentsOfURL:journalIn(root) error:nil];
    if (!j) return;
    DaisyGameSource *source = [[DaisyGameSource alloc] initWithRoot:root];
    BOOL over;
    if ([source.moved isEqual:j[@"id"]]) over = removeOld(root, manifest, j, NULL);
    else over = inFolder(j[@"newFolder"], ^(NSURL *folder) {
        for (NSString *k in @[@"part", @"name"]) {              // the name is in the journal only once nothing else has it
            NSString *n = j[k];
            if (n && ![n containsString:@"/"]) [fm() removeItemAtURL:[folder URLByAppendingPathComponent:n] error:nil];
        }
    });
    if (over) [fm() removeItemAtURL:journalIn(root) error:nil];
}

void daisy_files_settle(NSURL *root, NSURL *manifest) { @synchronized (DaisyGameSource.class) { settle(root, manifest); } }

static BOOL move(NSURL *root, NSURL *manifest, NSString *title, NSURL *folder, BOOL shared, NSString **stayed, DaisyProgress progress, NSError **outError) {
    __autoreleasing NSError *ignored = nil;
    NSError *__autoreleasing *error = outError ?: &ignored;
    settle(root, manifest);
    if ([fm() fileExistsAtPath:journalIn(root).path]) { *error = fail(8, @"An earlier move is not finished. Connect the drive it was with, then try again."); return NO; }
    DaisyGameFiles *files = [[DaisyGameFiles alloc] initWithManifest:manifest root:root];
    if (!files) { *error = fail(1, @"This game has its files inside."); return NO; }
    BOOL zipped = [files usesZip], local = !folder;
    NSURL *to = folder ?: documents();
    DaisyGameSource *source = [[DaisyGameSource alloc] initWithRoot:root];
    NSURL *from = zipped ? [source open] : nil;
    if (zipped && !from) { *error = source.place ? fail(3, @"%@ is not connected. Connect it again. The game's files are on it.", source.place) : fail(3, @"%@ is no longer where it was.", source.name ?: @"The game zip"); return NO; }
    if (!zipped && local) { *error = fail(4, @"The game's files are on this device already."); return NO; }
    if (from && [from.URLByDeletingLastPathComponent.URLByResolvingSymlinksInPath.path isEqual:to.URLByResolvingSymlinksInPath.path]) { *error = fail(4, @"The game's files are in that folder already."); return NO; }
    if (folder && [fm() isUbiquitousItemAtURL:folder]) { *error = fail(4, @"Choose a folder that is not in iCloud Drive. The device can remove files from there to save space, and then the game cannot read them."); return NO; }
    if (folder && [[to.URLByResolvingSymlinksInPath.path stringByAppendingString:@"/"] hasPrefix:[root.URLByResolvingSymlinksInPath.path stringByAppendingString:@"/"]]) { *error = fail(4, @"Choose another folder."); return NO; }
    NSArray<NSDictionary *> *large = nil;
    if (!zipped) {
        NSArray *missing = [files missing:progress error:error];
        if (!missing) return NO;
        if (missing.count) { *error = fail(4, @"Some of the game's files are missing. Add them first, then move them."); return NO; }
        large = files.movable;
        if (!large.count) { *error = fail(4, @"There is nothing to move. The game has no large files, and small ones stay in the app."); return NO; }
    }
    unsigned long long size = daisy_files_movable(root, manifest);
    if ((*error = noRoom(to, size, local))) return NO;
    NSDictionary *place = noteOf(to, error);
    if (!place) return NO;

    NSString *ident = NSUUID.UUID.UUIDString, *part = [NSString stringWithFormat:@".transplant-moving-%@.part", ident];
    NSMutableDictionary *j = [@{@"id": ident, @"newFolder": place, @"part": part, @"unpacked": @(!zipped), @"shared": @(shared), @"size": @(size)} mutableCopy];
    if (zipped) {
        j[@"oldName"] = from.lastPathComponent;
        j[@"was"] = source.saved;
        j[@"oldFolder"] = source.folderNote;                   // nil for a zip that was picked by itself
    }
    if (![j writeToURL:journalIn(root) error:error]) return NO;
    NSURL *copy = [to URLByAppendingPathComponent:part];
    int out = open(copy.fileSystemRepresentation, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0644);
    NSError *e = out < 0 ? wentWrong(errno, to) : nil;
    NSUInteger count = 0;
    if (!e) e = zipped ? copyInto(out, to, from, progress) : zipInto(out, to, [root URLByAppendingPathComponent:@"data"], large, progress, &count);
    if (!e && !zipped && !count) e = fail(4, @"There is nothing to move. Every large file changed since it was installed, so all of them stay in the app.");
    if (out >= 0) close(out);
    dieAt("copied");
    if (!e) {                                                 // it is this game's, and can be played from
        NSError *__autoreleasing no = nil;
        if (![files mount:copy error:&no]) e = no;
        else if (!files.streamedBytes) e = fail(4, @"The game cannot be played from this zip.");
        [files unmount];
    }
    NSURL *final = nil;
    if (!e) {
        NSCharacterSet *not = [NSCharacterSet characterSetWithCharactersInString:@"/:\\*?\"<>|"];
        NSString *stem = zipped ? from.lastPathComponent.stringByDeletingPathExtension : [[[title componentsSeparatedByCharactersInSet:not] componentsJoinedByString:@"-"].precomposedStringWithCanonicalMapping stringByAppendingString:@"-files"], *name = [stem stringByAppendingString:@".zip"];
        for (int i = 2; [fm() fileExistsAtPath:[to URLByAppendingPathComponent:name].path]; i++) name = [NSString stringWithFormat:@"%@ %d.zip", stem, i];
        final = [to URLByAppendingPathComponent:name];
        j[@"name"] = name;
        NSError *__autoreleasing no = nil;
        if (![j writeToURL:journalIn(root) error:&no]) e = no;
        else if (rename(copy.fileSystemRepresentation, final.fileSystemRepresentation)) e = wentWrong(errno, to);
        dieAt("named");
        if (!e && ![source remember:final in:place moved:ident error:&no]) e = no;       // the game uses the new one from here on
    }
    if (e) { settle(root, manifest); *error = e; return NO; }
    dieAt("switched");
    if (removeOld(root, manifest, j, stayed)) [fm() removeItemAtURL:journalIn(root) error:nil];
    return YES;
}
BOOL daisy_files_move(NSURL *root, NSURL *manifest, NSString *title, NSURL *folder, BOOL shared, NSString **stayed, DaisyProgress progress, NSError **error) {
    @synchronized (DaisyGameSource.class) { return move(root, manifest, title, folder, shared, stayed, progress, error); }
}
