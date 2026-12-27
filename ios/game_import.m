/* Imports a game's files from a zip or folder and checks them against the app's manifest. Foundation, zlib and libcompression
 * only, so tests/ios/test_import.py runs it on the Mac.
 *
 * <root>/.daisy-import.plist  path -> [sha256, size, mtime s, mtime ns] as installed. An entry whose attributes no longer
 *                             match the file marks one the program has written to; it is kept, as ios/seed_data.m does. */
#import "game_import.h"
#import "zip_stream.h"
#import "zip_blocks.h"
#include <CommonCrypto/CommonDigest.h>
#include <copyfile.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>
#include <zlib.h>

enum { IO_CHUNK = 1 << 20, IN_BLOCKS = 0xda15, TWICE };      /* zip methods of our own: ios/zip_blocks.h, and that deflated */
static BOOL blocksName(NSString *name) { return [name.lowercaseString hasSuffix:@DAISY_BLOCKS_SUFFIX]; }
static NSString *withoutSuffix(NSString *name) { return [name substringToIndex:name.length - (sizeof DAISY_BLOCKS_SUFFIX - 1)]; }

static NSError *fail(NSInteger code, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);
static NSError *fail(NSInteger code, NSString *format, ...) {
    va_list ap;
    va_start(ap, format);
    NSString *s = [[NSString alloc] initWithFormat:format arguments:ap];
    va_end(ap);
    return [NSError errorWithDomain:@"DaisyImport" code:code userInfo:@{NSLocalizedDescriptionKey: s}];
}
static NSError *cancelled(void) { return fail(NSUserCancelledError, @"Import cancelled."); }

/* Windows names: case-insensitive, either slash, one Unicode form. */
static NSString *keyFor(NSString *path) {
    return [[path stringByReplacingOccurrencesOfString:@"\\" withString:@"/"].precomposedStringWithCanonicalMapping
            lowercaseString];
}

static NSArray *attrsOf(const char *path) {
    struct stat st;
    if (lstat(path, &st) || !S_ISREG(st.st_mode)) return nil;
    return @[@((long long)st.st_size), @((long long)st.st_mtimespec.tv_sec), @((long long)st.st_mtimespec.tv_nsec)];
}

static NSString *hexOf(CC_SHA256_CTX *ctx) {
    unsigned char d[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(d, ctx);
    NSMutableString *s = [NSMutableString string];
    for (size_t i = 0; i < sizeof d; i++) [s appendFormat:@"%02x", d[i]];
    return s;
}

/* ---- zip: stored and deflated entries, ZIP64, read with pread from the original file ---- */
typedef struct { uint64_t offset, packed, size; uint16_t method, flags; uint32_t crc; BOOL strict; } zentry;
static uint16_t u16(const uint8_t *p) { return (uint16_t)(p[0] | p[1] << 8); }
static uint32_t u32(const uint8_t *p) { return u16(p) | (uint32_t)u16(p + 2) << 16; }
static uint64_t u64(const uint8_t *p) { return u32(p) | (uint64_t)u32(p + 4) << 32; }
static BOOL readAt(int fd, void *buf, size_t n, uint64_t off) {
    for (uint8_t *p = buf; n;) {
        ssize_t r = pread(fd, p, n, (off_t)off);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) return NO;
        p += r; off += (uint64_t)r; n -= (size_t)r;
    }
    return YES;
}

/* Never sanitize unsafe names into usable ones. Only central-directory names
   validated here are used for extraction, never names in local headers. */
/* A package goes to one folder of an iPhone's own disk, so a name only has to stay in it. A Mac game has names that Windows
   does not know, such as "Level: 2" or "con". */
static BOOL safePackageName(NSString *name) {
    if (!name.length || [name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 900) return NO;
    for (NSString *part in [name componentsSeparatedByString:@"/"])
        if (!part.length || [part isEqual:@"."] || [part isEqual:@".."] || [part lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 255) return NO;
    return YES;
}
static BOOL safeModName(NSString *name) {
    if (!name.length || [name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 512 ||
        [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound ||
        [name rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@":*?\"<>|"]].location != NSNotFound) return NO;
    NSArray *parts = [name componentsSeparatedByString:@"/"];
    if (parts.count > 32) return NO;
    for (NSString *part in parts) {
        if (!part.length || [part hasSuffix:@"."] || [part hasSuffix:@" "] ||
            [part lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 255) return NO;
        NSString *stem = [part componentsSeparatedByString:@"."].firstObject;
        if ([@[@"con",@"prn",@"aux",@"nul"] containsObject:stem] ||
            (stem.length == 4 && ([stem hasPrefix:@"com"] || [stem hasPrefix:@"lpt"]) &&
             [stem characterAtIndex:3] >= '0' && [stem characterAtIndex:3] <= '9')) return NO;
    }
    return YES;
}

/* Whose zip it is: a game's files, which are checked by hash; a mod; a game package. The last two are strict. */
enum { GameZip, ModZip, PackageZip };
static NSDictionary<NSString *, NSData *> *readDirectory(int fd, int whose, NSError **error) {
    BOOL strict = whose != GameZip, package = whose == PackageZip;
    struct stat st;
    if (fstat(fd, &st)) { *error = fail(1, @"Could not read the zip: %s", strerror(errno)); return nil; }
    uint64_t end = (uint64_t)st.st_size;
    size_t tail = (size_t)MIN(end, 65557u);
    NSMutableData *t = [NSMutableData dataWithLength:tail];
    const uint8_t *b = t.bytes;
    NSError *bad = fail(2, @"This is not a complete zip file. Copy it again and retry.");
    if (tail < 22 || !readAt(fd, t.mutableBytes, tail, end - tail)) { *error = bad; return nil; }
    size_t e = tail - 22;
    while (u32(b + e) != 0x06054b50 || e + 22 + u16(b + e + 20) > tail) { if (!e--) { *error = bad; return nil; } }
    uint64_t count = u16(b + e + 10), size = u32(b + e + 12), off = u32(b + e + 16);
    uint8_t loc[20], z64[56];
    uint64_t eocd = end - tail + e;
    if (eocd >= 20 && readAt(fd, loc, 20, eocd - 20) && u32(loc) == 0x07064b50) {
        if (!readAt(fd, z64, 56, u64(loc + 8)) || u32(z64) != 0x06064b50) { *error = bad; return nil; }
        count = u64(z64 + 32); size = u64(z64 + 40); off = u64(z64 + 48);
    }
    if (whose == ModZip && (size > (16u << 20) || count > 10000)) {
        *error = fail(10, @"Mod ZIP directory exceeds 10,000 entries or 16 MiB."); return nil;
    }
    uint64_t budget = package ? 1ull << 40 : 1u << 30, packedBudget = package ? 1ull << 40 : 2u << 30, longest = package ? 1ull << 36 : 512u << 20;
    NSMutableSet *seen = strict ? [NSMutableSet set] : nil;
    if (size > (1u << 30) || off > end || size > end - off) { *error = bad; return nil; }
    NSMutableData *cd = [NSMutableData dataWithLength:(NSUInteger)size];
    if (size && !readAt(fd, cd.mutableBytes, (size_t)size, off)) { *error = bad; return nil; }

    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    const uint8_t *p = cd.bytes, *stop = p + size;
    NSError *wrong = nil;                                   // not *error: what a pool holds is gone after it
    for (uint64_t i = 0; i < count; i++) @autoreleasepool {
        if (stop - p < 46 || u32(p) != 0x02014b50) { wrong = bad; break; }
        size_t nl = u16(p + 28), xl = u16(p + 30), cl = u16(p + 32);
        if ((size_t)(stop - p) < 46 + nl + xl + cl) { wrong = bad; break; }
        zentry z = {.offset = u32(p + 42), .packed = u32(p + 20), .size = u32(p + 24), .method = u16(p + 10), .flags = u16(p + 8), .crc = u32(p + 16)};
        for (const uint8_t *x = p + 46 + nl, *xe = x + xl; xe - x >= 4;) {
            size_t n = u16(x + 2);
            const uint8_t *v = x + 4, *ve = v + n;
            if (ve > xe) break;
            if (u16(x) == 1) {
                uint64_t *slots[] = {&z.size, &z.packed, &z.offset};
                for (int k = 0; k < 3; k++)
                    if (*slots[k] == 0xffffffff && ve - v >= 8) { *slots[k] = u64(v); v += 8; }
            }
            x = ve;
        }
        NSString *name = [[NSString alloc] initWithBytes:p + 46 length:nl encoding:NSUTF8StringEncoding]
            ?: [[NSString alloc] initWithBytes:p + 46 length:nl encoding:
                CFStringConvertEncodingToNSStringEncoding(kCFStringEncodingDOSLatinUS)];
        if (strict) {
            z.strict = YES;
            NSString *own = name;
            name = keyFor(name);
            BOOL dir = [name hasSuffix:@"/"];
            NSString *path = dir ? [name substringToIndex:name.length-1] : name;
            mode_t kind = u16(p+40) & S_IFMT;
            if (!(package ? safePackageName(path) : safeModName(path)) || memchr(p+46, 0, nl) || [seen containsObject:path] ||
                (kind && kind != (dir ? S_IFDIR : S_IFREG)) || (dir && z.size) ||
                (z.flags & ~0x80e) || (z.method != 0 && z.method != 8) ||
                z.offset >= off || z.packed > off-z.offset || z.packed > packedBudget ||
                z.size > longest || z.size > budget) {
                wrong = fail(10, @"Unsafe, duplicate, oversized or unsupported entry in the zip (%llu).", (unsigned long long)i+1);
                break;
            }
            [seen addObject:path];
            budget -= z.size;
            packedBudget -= z.packed;
            if (package) { if (!dir) out[own] = [NSData dataWithBytes:&z length:sizeof z]; p += 46 + nl + xl + cl; continue; }
        }
        if (!strict && blocksName(name)) {
            z.method = z.method ? TWICE : IN_BLOCKS;
            name = withoutSuffix(name);
        }
        if (name.length && ![name hasSuffix:@"/"]) out[keyFor(name)] = [NSData dataWithBytes:&z length:sizeof z];
        p += 46 + nl + xl + cl;
    }
    if (wrong) { *error = wrong; return nil; }
    return out;
}

/* Where a stored entry's bytes start, 0 if they are not all there. */
static uint64_t startOf(int fd, const zentry *z) {
    uint8_t h[30];
    struct stat st;
    if (z->flags & 1 || fstat(fd, &st) || !readAt(fd, h, 30, z->offset) || u32(h) != 0x04034b50) return 0;
    uint64_t off = z->offset + 30 + u16(h + 26) + u16(h + 28);
    return off <= (uint64_t)st.st_size && z->packed <= (uint64_t)st.st_size - off ? off : 0;
}
/* A file in blocks, `size` bytes from `off` on, described as ios/zip_stream.h has it. nil when it is damaged. */
static NSData *blocksOf(int fd, uint64_t off, uint64_t size, daisy_blocks *head) {
    if (size < sizeof *head || !readAt(fd, head, sizeof *head, off) || !daisy_blocks_valid(head, NULL, size)) return nil;
    size_t starts = ((size_t)head->count + 1) * sizeof(uint64_t), table = head->count * sizeof(daisy_block);
    NSMutableData *d = [NSMutableData dataWithLength:sizeof(daisy_zip_part) + starts + table];
    if (!d) return nil;
    daisy_zip_part *part = d.mutableBytes;
    *part = (daisy_zip_part){.size = head->size, .crc = head->crc, .count = head->count};
    uint64_t *start = (uint64_t *)(part + 1);
    daisy_block *b = (daisy_block *)(start + head->count + 1);
    if (!readAt(fd, b, table, off + sizeof *head) || !daisy_blocks_valid(head, b, size)) return nil;
    start[0] = off + sizeof *head + table;
    for (uint32_t i = 0; i < head->count; i++) start[i + 1] = start[i] + b[i].packed;
    return d;
}

typedef BOOL (^Sink)(const void *bytes, size_t n);   /* NO stops the read */

static NSString *readBlocks(int fd, uint64_t off, uint64_t size, Sink sink) {
    daisy_blocks head;
    NSData *d = blocksOf(fd, off, size, &head);
    daisy_block_room *room = daisy_block_room_new();
    NSMutableData *out = [NSMutableData dataWithLength:DAISY_BLOCK];
    if (!room || !out) { daisy_block_room_free(room); return @"could not be unpacked"; }
    const uint64_t *start = (const uint64_t *)((const daisy_zip_part *)d.bytes + 1);
    const daisy_block *b = (const daisy_block *)(start + head.count + 1);
    NSString *why = d ? nil : @"is damaged in the zip";
    for (uint32_t i = 0; !why && i < head.count; i++) {
        size_t n = (size_t)MIN((uint64_t)DAISY_BLOCK, head.size - (uint64_t)i * DAISY_BLOCK);
        if (!readAt(fd, daisy_block_packed(room), b[i].packed, start[i]) ||
            !daisy_block_unpack(room, &b[i], daisy_block_packed(room), out.mutableBytes, n)) why = @"is damaged in the zip";
        else if (!sink(out.bytes, n)) break;
    }
    daisy_block_room_free(room);
    return why;
}

/* nil on success, else why the entry could not be read. The sink reports its own failures. */
static NSString *readEntry(int fd, const zentry *z, Sink sink) {
    if (z->flags & 1) return @"is password-protected";
    if (z->method == TWICE) return @"was zipped again. Use the game zip as it was made";
    if (z->method == IN_BLOCKS) {
        uint64_t off = startOf(fd, z);
        return off ? readBlocks(fd, off, z->packed, sink) : @"is damaged in the zip";
    }
    if (z->method != 0 && z->method != 8) return @"uses a compression method other than Deflate";
    uint8_t h[30];
    if (!readAt(fd, h, 30, z->offset) || u32(h) != 0x04034b50) return @"is damaged in the zip";
    uint64_t off = z->offset + 30 + u16(h + 26) + u16(h + 28), left = z->packed;
    NSMutableData *in = [NSMutableData dataWithLength:IO_CHUNK], *out = [NSMutableData dataWithLength:IO_CHUNK];
    z_stream s = {0};
    if (z->method == 8 && inflateInit2(&s, -15) != Z_OK) return @"could not be unpacked";
    NSString *why = nil;
    int r = Z_OK;
    while (!why && left && r != Z_STREAM_END) {
        size_t n = (size_t)MIN(left, (uint64_t)IO_CHUNK);
        if (!readAt(fd, in.mutableBytes, n, off)) { why = @"is damaged in the zip"; break; }
        off += n; left -= n;
        if (z->method == 0) {
            if (!sink(in.bytes, n)) break;
            continue;
        }
        s.next_in = in.mutableBytes; s.avail_in = (uInt)n;
        do {
            s.next_out = out.mutableBytes; s.avail_out = IO_CHUNK;
            r = inflate(&s, Z_NO_FLUSH);
            if (r != Z_OK && r != Z_STREAM_END && (r != Z_BUF_ERROR || (z->strict && s.avail_in))) { why = @"is damaged in the zip"; break; }
            size_t got = IO_CHUNK - s.avail_out;
            if (got && !sink(out.bytes, got)) { left = 0; break; }
        } while (r != Z_STREAM_END && (s.avail_in || !s.avail_out));
    }
    if (z->strict && z->method == 8 && (r != Z_STREAM_END || left || s.avail_in))
        why = @"has an incomplete or oversized compressed stream";
    if (z->method == 8) inflateEnd(&s);
    return why;
}

/* Caller owns a newly-created UUID folder and discards it on any failure. */
static BOOL unpack(int fd, int whose, NSURL *folder, NSError **error) {
    NSDictionary *entries = readDirectory(fd, whose, error);
    NSError *failure = nil;
    BOOL ok = entries != nil;
    for (NSString *path in entries) @autoreleasepool {
        const zentry *z = [entries[path] bytes];
        NSURL *url = [folder URLByAppendingPathComponent:path];
        if (![NSFileManager.defaultManager createDirectoryAtURL:url.URLByDeletingLastPathComponent
                                      withIntermediateDirectories:YES attributes:nil error:&failure]) { ok = NO; break; }
        int dest = open(url.fileSystemRepresentation, O_CREAT | O_WRONLY | O_EXCL | O_NOFOLLOW, 0600);
        if (dest < 0) { failure = fail(10, @"Could not create %@ (%s).", path, strerror(errno)); ok = NO; break; }
        __block uint64_t remaining = z->size;
        __block uLong crc = crc32(0, NULL, 0);
        __block BOOL failed = NO;
        NSString *why = readEntry(fd,z,^BOOL(const void *bytes, size_t n) {
            if (n > remaining || write(dest,bytes,n) != (ssize_t)n) { failed = YES; return NO; }
            remaining -= n;
            crc = crc32(crc, bytes, (uInt)n);
            return YES;
        });
        if (close(dest) || why || failed || remaining || crc != z->crc) {
            failure = fail(10, @"%@ %@.", path, why ?: @"failed extraction or CRC verification"); ok = NO; break;
        }
    }
    if (failure) *error = failure;
    return ok;
}
BOOL daisy_unpack_mod(int fd, NSURL *folder, NSError **error) { return unpack(fd, ModZip, folder, error); }
BOOL daisy_zip_name(NSString *path) { return safePackageName(keyFor(path)); }
BOOL daisy_unpack_game(int fd, NSURL *folder, NSError **error) { return unpack(fd, PackageZip, folder, error); }

static NSString *readPlain(int fd, Sink sink) {
    NSMutableData *buf = [NSMutableData dataWithLength:IO_CHUNK];
    for (;;) {
        ssize_t n = read(fd, buf.mutableBytes, IO_CHUNK);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) return @"could not be read";
        if (!n || !sink(buf.bytes, (size_t)n)) return nil;
    }
}

@implementation DaisyGameFiles {
    NSArray<NSDictionary *> *_files;
    NSArray<NSString *> *_folders;
    NSURL *_root, *_data, *_recordURL;
    NSMutableDictionary<NSString *, NSArray *> *_record;
    CFAbsoluteTime _saved;
    NSDictionary<NSString *, NSData *> *_parts;         /* what the mounted zip can keep */
    NSData *_ending;                                    /* tells the mounted zip from another: size and last 64 KB */
}

- (instancetype)initWithManifest:(NSURL *)manifest root:(NSURL *)root {
    if (!(self = [super init])) return nil;
    NSDictionary *m = [NSDictionary dictionaryWithContentsOfURL:manifest error:nil];
    if (![m[@"format"] isEqual:@1] || ![m[@"files"] isKindOfClass:NSArray.class]) return nil;
    _files = m[@"files"];
    _folders = m[@"folders"];
    for (NSDictionary *f in _files) _totalBytes += [f[@"size"] unsignedLongLongValue];
    _root = root;
    _data = [root URLByAppendingPathComponent:@"data" isDirectory:YES];
    _recordURL = [root URLByAppendingPathComponent:@".daisy-import.plist"];
    _record = [NSMutableDictionary dictionaryWithContentsOfURL:_recordURL] ?: [NSMutableDictionary dictionary];
    return self;
}

/* The files that can stay in the zip: large, stored as they are or in blocks, not code, and of the expected size. */
- (NSDictionary *)partsIn:(int)zip entries:(NSDictionary *)entries prefix:(NSString *)prefix {
    NSMutableDictionary *parts = [NSMutableDictionary dictionary];
    for (NSDictionary *f in _files) @autoreleasepool {
        if ([f[@"code"] boolValue] || [f[@"size"] unsignedLongLongValue] <= DAISY_STREAM_ABOVE) continue;
        NSString *key = keyFor(f[@"path"]);
        const zentry *z = [entries[[prefix stringByAppendingString:key]] bytes];
        uint64_t size = [f[@"size"] unsignedLongLongValue];
        if (z && z->method == IN_BLOCKS) {
            daisy_blocks head;
            uint64_t off = startOf(zip, z);
            NSData *d = off ? blocksOf(zip, off, z->packed, &head) : nil;
            NSMutableString *sha = [NSMutableString string];
            for (size_t i = 0; d && i < sizeof head.sha256; i++) [sha appendFormat:@"%02x", head.sha256[i]];
            if (d && head.size == size && [sha isEqual:f[@"sha256"]]) parts[key] = d;
        } else if (z && !z->method && z->packed == z->size && z->size == size) {
            daisy_zip_part part = {.offset = startOf(zip, z), .size = z->size, .crc = z->crc};
            if (part.offset) parts[key] = [NSData dataWithBytes:&part length:sizeof part];
        }
    }
    return parts;
}
static NSData *endingOf(int zip) {
    struct stat st;
    if (fstat(zip, &st) || !S_ISREG(st.st_mode)) return nil;
    uint64_t size = (uint64_t)st.st_size, tail = MIN(size, 65536u);
    NSMutableData *d = [NSMutableData dataWithBytes:&size length:sizeof size];
    d.length += (NSUInteger)tail;
    return readAt(zip, (uint8_t *)d.mutableBytes + sizeof size, (size_t)tail, size - tail) ? d : nil;
}
- (BOOL)reconnect:(NSURL *)source {
    int zip = open(source.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (zip < 0) return NO;
    if (!_ending || ![endingOf(zip) isEqual:_ending]) { close(zip); return NO; }
    daisy_zip_remount(zip);
    return YES;
}
- (BOOL)mount:(NSURL *)source error:(NSError **)outError {
    __autoreleasing NSError *ignored = nil;
    NSError *__autoreleasing *error = outError ?: &ignored;
    int zip = open(source.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (zip < 0) { *error = fail(3, @"Could not open %@: %s", source.lastPathComponent, strerror(errno)); return NO; }
    NSDictionary *entries = readDirectory(zip, GameZip, error);
    if (!entries) { close(zip); return NO; }
    NSMutableSet *wanted = [NSMutableSet set];
    for (NSDictionary *f in _files) @autoreleasepool { [wanted addObject:keyFor(f[@"path"])]; }
    NSString *prefix = prefixIn(entries.allKeys, wanted);
    if (!prefix) { close(zip); *error = fail(4, @"%@ does not contain this game's files.", source.lastPathComponent); return NO; }
    _parts = [self partsIn:zip entries:entries prefix:prefix];
    _streamedBytes = 0;
    for (NSData *d in _parts.allValues) _streamedBytes += ((const daisy_zip_part *)d.bytes)->size;
    _ending = endingOf(zip);
    daisy_zip_mount(zip, _parts);
    return YES;
}
- (void)unmount { _parts = nil; _ending = nil; _streamedBytes = 0; daisy_zip_mount(-1, nil); }
- (BOOL)usesZip {
    for (NSDictionary *f in _files) @autoreleasepool {
        if ([f[@"size"] unsignedLongLongValue] > DAISY_STREAM_ABOVE && daisy_zip_placeholder([self pathFor:f].fileSystemRepresentation, NULL)) return YES;
    }
    return NO;
}

- (NSArray<NSDictionary *> *)movable {
    NSMutableArray *all = [NSMutableArray array];
    for (NSDictionary *f in _files) @autoreleasepool {
        if ([f[@"code"] boolValue] || [f[@"size"] unsignedLongLongValue] <= DAISY_STREAM_ABOVE) continue;
        const char *path = [self pathFor:f].fileSystemRepresentation;
        NSArray *attrs = attrsOf(path), *rec = _record[f[@"path"]];
        if (attrs && rec && [attrs[0] isEqual:f[@"size"]] && [rec[0] isEqual:f[@"sha256"]] && !daisy_zip_placeholder(path, NULL) &&
            [attrs isEqualToArray:[rec subarrayWithRange:NSMakeRange(1, 3)]]) [all addObject:f];
    }
    return all;
}
- (NSUInteger)fileCount { return _files.count; }
- (NSString *)pathFor:(NSDictionary *)f { return [_data.path stringByAppendingPathComponent:f[@"path"]]; }

- (BOOL)save:(NSError **)error {
    _saved = CFAbsoluteTimeGetCurrent();
    NSData *d = [NSPropertyListSerialization dataWithPropertyList:_record format:NSPropertyListBinaryFormat_v1_0
                                                          options:0 error:error];
    return d && [d writeToURL:_recordURL options:NSDataWritingAtomic error:error];
}

- (void)installed:(NSDictionary *)f {
    NSString *path = [self pathFor:f];
    NSArray *attrs = attrsOf(path.fileSystemRepresentation);
    if (!attrs) return;
    _record[f[@"path"]] = [@[f[@"sha256"]] arrayByAddingObjectsFromArray:attrs];
    /* Replaceable from the zip, so not in backups. A file the program rewrites by rename loses this and is backed up. */
    [[NSURL fileURLWithPath:path] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
}

- (NSArray<NSDictionary *> *)needed:(DaisyProgress)progress error:(NSError **)error {
    NSDictionary *seed = [NSDictionary dictionaryWithContentsOfURL:[_root URLByAppendingPathComponent:@".daisy-seed.plist"]];
    NSMutableArray *needed = [NSMutableArray array], *unknown = [NSMutableArray array];
    unsigned long long total = 0, done = 0;
    BOOL stopped = NO;
    for (NSDictionary *f in _files) @autoreleasepool {          // a path as C text is kept until its pool ends: 1.7 KB for each of 60,000 files
        NSArray *attrs = attrsOf([self pathFor:f].fileSystemRepresentation), *rec = _record[f[@"path"]], *was = seed[f[@"path"]];
        BOOL code = [f[@"code"] boolValue], held = NO;
        if (attrs && [f[@"size"] unsignedLongLongValue] > DAISY_STREAM_ABOVE &&
            daisy_zip_placeholder([self pathFor:f].fileSystemRepresentation, &held) && !(held && _streaming)) {
            [needed addObject:f];
            continue;
        }
        if (rec) {
            BOOL same = [rec[0] isEqual:f[@"sha256"]];
            BOOL pristine = attrs && ([attrs isEqualToArray:[rec subarrayWithRange:NSMakeRange(1, 3)]] ||
                                      [attrs isEqualToArray:was]);
            /* Not code: the program may have rewritten or deleted a file it was given. That is its business. */
            if (code ? same && attrs : same || !pristine) continue;
            [needed addObject:f];
        } else if (!attrs) {
            [needed addObject:f];
        } else if (!code && was && ![attrs isEqualToArray:was]) {   /* a bundled copy the program changed */
            [self installed:f];
        } else if (![attrs[0] isEqual:f[@"size"]]) {
            [needed addObject:f];
        } else {
            [unknown addObject:f];
            total += [f[@"size"] unsignedLongLongValue];
        }
    }
    for (NSDictionary *f in unknown) @autoreleasepool {
        CC_SHA256_CTX sha, *ctx = &sha;
        CC_SHA256_Init(ctx);
        __block unsigned long long at = done;
        __block BOOL go = YES;
        int fd = open([self pathFor:f].fileSystemRepresentation, O_RDONLY);
        if (fd >= 0) {
            readPlain(fd, ^BOOL(const void *b, size_t n) {
                CC_SHA256_Update(ctx, b, (CC_LONG)n);
                at += n;
                return go = !progress || progress(@"Checking game files already here", at, total);
            });
            close(fd);
        }
        if (!go) { stopped = YES; break; }
        done += [f[@"size"] unsignedLongLongValue];
        if ([hexOf(ctx) isEqual:f[@"sha256"]]) [self installed:f];
        else [needed addObject:f];
    }
    if (unknown.count && ![self save:error]) return nil;
    if (stopped) { if (error) *error = cancelled(); return nil; }
    return needed;
}

- (NSArray<NSString *> *)missing:(DaisyProgress)progress error:(NSError **)error {
    if (![NSFileManager.defaultManager createDirectoryAtURL:_data withIntermediateDirectories:YES attributes:nil error:error])
        return nil;
    return [[self needed:progress error:error] valueForKey:@"path"];
}

/* The folder inside the source that holds the game: the prefix under which most wanted files are found. */
static NSString *prefixIn(NSArray<NSString *> *names, NSSet<NSString *> *wanted) {
    NSMutableDictionary<NSString *, NSNumber *> *votes = [NSMutableDictionary dictionary];
    for (NSString *name in names) @autoreleasepool {
        for (NSUInteger at = 0;;) {
            if ([wanted containsObject:[name substringFromIndex:at]]) {
                NSString *p = [name substringToIndex:at];
                votes[p] = @(votes[p].integerValue + 1);
            }
            NSRange r = [name rangeOfString:@"/" options:0 range:NSMakeRange(at, name.length - at)];
            if (r.location == NSNotFound) break;
            at = NSMaxRange(r);
        }
    }
    NSString *best = nil;
    for (NSString *p in votes) {
        NSInteger d = best ? votes[p].integerValue - votes[best].integerValue : 1;
        if (d > 0 || (d == 0 && (p.length < best.length || (p.length == best.length && [p compare:best] < 0)))) best = p;
    }
    return best;
}

static NSString *listOf(NSArray<NSString *> *names) {
    NSUInteger n = MIN(names.count, 4u);
    NSString *s = [[names subarrayWithRange:NSMakeRange(0, n)] componentsJoinedByString:@"\n"];
    return names.count > n ? [s stringByAppendingFormat:@"\nand %lu more", (unsigned long)(names.count - n)] : s;
}

- (BOOL)importFrom:(NSURL *)source progress:(DaisyProgress)progress error:(NSError **)outError {
    __autoreleasing NSError *ignored = nil;
    NSError *__autoreleasing *error = outError ?: &ignored;
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm createDirectoryAtURL:_data withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:source.path isDirectory:&isDir]) { *error = fail(3, @"Could not open %@.", source.lastPathComponent); return NO; }
    int zip = -1;
    BOOL leave = _streaming && !isDir;
    if (leave && ![self mount:source error:error]) return NO;
    NSArray<NSDictionary *> *needed = [self needed:progress error:error];
    if (!needed) return NO;
    NSMutableDictionary<NSString *, id> *have = [NSMutableDictionary dictionary];   /* key -> zentry or path */
    if (isDir) {
        NSString *rel;
        for (NSDirectoryEnumerator *en = [fm enumeratorAtPath:source.path]; (rel = en.nextObject);)
            if ([en.fileAttributes.fileType isEqual:NSFileTypeRegular]) have[keyFor(blocksName(rel) ? withoutSuffix(rel) : rel)] = [source.path stringByAppendingPathComponent:rel];
    } else {
        zip = open(source.fileSystemRepresentation, O_RDONLY);
        if (zip < 0) { *error = fail(3, @"Could not open %@: %s", source.lastPathComponent, strerror(errno)); return NO; }
        fcntl(zip, F_NOCACHE, 1);
        NSDictionary *entries = readDirectory(zip, GameZip, error);
        if (!entries) { close(zip); return NO; }
        [have addEntriesFromDictionary:entries];
    }

    NSMutableSet *wanted = [NSMutableSet set];
    for (NSDictionary *f in _files) @autoreleasepool { [wanted addObject:keyFor(f[@"path"])]; }
    NSString *prefix = prefixIn(have.allKeys, wanted);
    if (leave) {
        NSMutableArray *unpack = [NSMutableArray array];
        NSError *unwritten = nil;
        NSSet<NSString *> *lacking = [NSSet setWithArray:[needed valueForKey:@"path"]];   /* a set of dictionaries compares them all */
        [fm removeItemAtURL:[_root URLByAppendingPathComponent:@".daisy-seeded"] error:nil];   /* a full build has to fill these again */
        for (NSDictionary *f in _files) @autoreleasepool {
            NSData *part = _parts[keyFor(f[@"path"])];
            const char *path = [self pathFor:f].fileSystemRepresentation;
            BOOL missing = [lacking containsObject:f[@"path"]];
            if (!part) { if (missing) [unpack addObject:f]; continue; }
            NSArray *attrs = attrsOf(path), *rec = _record[f[@"path"]];
            if (!missing && (daisy_zip_placeholder(path, NULL) || !attrs || !rec ||
                             ![attrs isEqualToArray:[rec subarrayWithRange:NSMakeRange(1, 3)]])) continue;
            [fm createDirectoryAtPath:[self pathFor:f].stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
            if (!daisy_zip_leave(path, keyFor(f[@"path"]), part.bytes, [f[@"mtime"] longValue])) {
                unwritten = fail(6, @"Could not write game files: %s", strerror(errno));
                break;
            }
            [self installed:f];
        }
        if (unwritten) { *error = unwritten; close(zip); [self save:nil]; return NO; }
        needed = unpack;
    }
    unsigned long long total = 0;
    for (NSDictionary *f in needed) total += [f[@"size"] unsignedLongLongValue];
    if (!prefix) {
        if (zip >= 0) close(zip);
        *error = fail(4, @"%@ does not contain this game's files.", source.lastPathComponent);
        return NO;
    }
    if (!isDir) {
        NSNumber *room = nil;
        [_data getResourceValue:&room forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
        if (room.longLongValue > 0 && room.unsignedLongLongValue < total + (256ull << 20)) {
            close(zip);
            *error = fail(5, @"Not enough space. The game needs %@ more and %@ is free.",
                          [NSByteCountFormatter stringFromByteCount:(long long)total countStyle:NSByteCountFormatterCountStyleFile],
                          [NSByteCountFormatter stringFromByteCount:room.longLongValue countStyle:NSByteCountFormatterCountStyleFile]);
            return NO;
        }
    }

    char tmp[PATH_MAX];
    if (![[_root.path stringByAppendingPathComponent:@".daisy-import.tmp"] getFileSystemRepresentation:tmp maxLength:sizeof tmp]) {
        if (zip >= 0) close(zip);
        *error = fail(6, @"The app folder path is too long.");
        return NO;
    }
    NSMutableArray<NSString *> *absent = [NSMutableArray array], *wrong = [NSMutableArray array], *wrongCode = [NSMutableArray array];
    __block unsigned long long done = 0;
    __block NSError *stop = nil;
    for (NSDictionary *f in needed) @autoreleasepool {
        NSString *path = f[@"path"];
        unsigned long long size = [f[@"size"] unsignedLongLongValue], before = done;
        id src = have[[prefix stringByAppendingString:keyFor(path)]];
        if (!src) { [absent addObject:path]; done += size; continue; }

        CC_SHA256_CTX sha, *ctx = &sha;
        CC_SHA256_Init(ctx);
        NSString *why = nil;
        __block unsigned long long got = 0;
        unlink(tmp);
        /* A folder on the same volume is cloned, which takes no extra space, and the clone is what gets checked. */
        BOOL inBlocks = isDir && blocksName(src);
        BOOL cloned = isDir && !inBlocks && copyfile([src fileSystemRepresentation], tmp, NULL, COPYFILE_DATA | COPYFILE_CLONE_FORCE) == 0;
        if (cloned) chmod(tmp, 0644);
        else unlink(tmp);
        int out = open(tmp, cloned ? O_RDWR : O_RDWR | O_CREAT | O_EXCL, 0644);
        if (out < 0) { stop = fail(6, @"Could not write game files: %s", strerror(errno)); break; }
        Sink sink = ^BOOL(const void *bytes, size_t n) {
            if ((got += n) > size) return NO;   /* never write past the size the manifest gives */
            CC_SHA256_Update(ctx, bytes, (CC_LONG)n);
            for (const uint8_t *p = bytes, *e = p + n; !cloned && p < e;) {
                ssize_t w = write(out, p, (size_t)(e - p));
                if (w < 0 && errno == EINTR) continue;
                if (w <= 0) {
                    stop = errno == ENOSPC ? fail(5, @"The device ran out of space.") : fail(6, @"Could not write game files: %s", strerror(errno));
                    return NO;
                }
                p += w;
            }
            done += n;
            if (progress && !progress(path.lastPathComponent, done, total)) { stop = cancelled(); return NO; }
            return YES;
        };
        if (cloned) {
            why = readPlain(out, sink);
        } else if (isDir) {
            int in = open([src fileSystemRepresentation], O_RDONLY);
            struct stat st;
            why = in < 0 || fstat(in, &st) ? @"could not be opened" : inBlocks ? readBlocks(in, 0, (uint64_t)st.st_size, sink) : readPlain(in, sink);
            if (in >= 0) close(in);
        } else {
            zentry z;
            [(NSData *)src getBytes:&z length:sizeof z];
            why = readEntry(zip, &z, sink);
        }
        done = before + size;
        if (!stop && !why && got == size && [hexOf(ctx) isEqual:f[@"sha256"]]) {
            struct timeval tv = {.tv_sec = [f[@"mtime"] longValue]}, times[] = {tv, tv};
            futimes(out, times);
            NSString *dst = [self pathFor:f];
            [fm createDirectoryAtPath:dst.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
            if (fsync(out) || rename(tmp, dst.fileSystemRepresentation)) stop = fail(6, @"Could not write %@: %s", path, strerror(errno));
            else [self installed:f];
        } else if (!stop) {
            [([f[@"code"] boolValue] ? wrongCode : wrong) addObject:why ? [NSString stringWithFormat:@"%@ %@", path, why] : path];
        }
        close(out);
        unlink(tmp);
        if (stop) break;
        if (CFAbsoluteTimeGetCurrent() - _saved > 5) [self save:nil];   /* an interrupted import continues from here */
    }
    if (zip >= 0) close(zip);
    NSError *saveError = nil;
    BOOL saved = [self save:&saveError];
    if (stop) { *error = stop; return NO; }
    if (!saved) { *error = saveError; return NO; }

    NSMutableArray *parts = [NSMutableArray array];
    if (wrongCode.count) [parts addObject:[NSString stringWithFormat:@"This app was built from a different version of:\n%@", listOf(wrongCode)]];
    if (wrong.count) [parts addObject:[NSString stringWithFormat:@"Damaged or from another version:\n%@", listOf(wrong)]];
    if (absent.count) [parts addObject:[NSString stringWithFormat:@"Missing from %@:\n%@", source.lastPathComponent, listOf(absent)]];
    if (parts.count) { *error = fail(7, @"%@", [parts componentsJoinedByString:@"\n\n"]); return NO; }
    for (NSString *d in _folders)
        [fm createDirectoryAtURL:[_data URLByAppendingPathComponent:d] withIntermediateDirectories:YES attributes:nil error:nil];
    return YES;
}
@end
