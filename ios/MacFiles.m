#import "MacFiles.h"
#include <copyfile.h>
#include <sys/stat.h>

NSString *const DaisyMacList = @"MacFiles.plist";        // {came: {path: what is() says}, code: [path], links: [path]}
static NSString *const kept = @"Game Folder";
static NSFileManager *fm(void) { return NSFileManager.defaultManager; }
static NSString *in(NSString *folder, NSString *path) { return path.length ? [folder stringByAppendingPathComponent:path] : folder; }
/* "folder", "link", or a file's size and time. nil: nothing is there. */
static id is(NSString *at) {
    struct stat st;
    if (lstat(at.fileSystemRepresentation, &st)) return nil;
    if (S_ISDIR(st.st_mode)) return @"folder";
    if (S_ISLNK(st.st_mode)) return @"link";
    return @[@((long long)st.st_size), @((long long)st.st_mtimespec.tv_sec), @((long long)st.st_mtimespec.tv_nsec)];
}
static BOOL ours(NSString *at) {
    NSString *to = [fm() destinationOfSymbolicLinkAtPath:at error:nil];
    return to.isAbsolutePath && [to.pathComponents containsObject:kept];
}
static NSArray<NSString *> *inside(NSString *folder) { return [fm() contentsOfDirectoryAtPath:folder error:nil] ?: @[]; }
static NSURL *listOf(NSURL *package) { return [package URLByAppendingPathComponent:DaisyMacList]; }

static void walk(NSString *top, NSString *path, NSMutableDictionary *all) {
    for (NSString *n in inside(in(top, path))) @autoreleasepool {
        NSString *p = in(path, n), *at = in(top, p);
        id what = is(at);
        if (!what || ([what isEqual:@"link"] && ours(at))) continue;
        all[p] = what;
        if ([what isEqual:@"folder"]) walk(top, p, all);
    }
}
static NSMutableDictionary *cameWith(NSURL *package) {
    NSMutableDictionary *came = [NSMutableDictionary dictionary], *list = [NSMutableDictionary dictionary];
    walk([package.path stringByAppendingPathComponent:@"Mac"], @"", came);
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfURL:[package URLByAppendingPathComponent:@"Info.plist"]];
    for (NSString *p in [info[@"TransplantLinks"] isKindOfClass:NSDictionary.class] ? info[@"TransplantLinks"] : @{})       // made at the first start
        if ([p hasPrefix:@"Mac/"]) came[[p substringFromIndex:4]] = @"link";
    NSMutableArray *code = [NSMutableArray array];                                                                      // signing changes it
    for (NSString *p in [info[@"TransplantCode"] isKindOfClass:NSArray.class] ? info[@"TransplantCode"] : @[])
        if ([p isKindOfClass:NSString.class] && [p hasPrefix:@"Mac/"]) [code addObject:[p substringFromIndex:4]];
    list[@"came"] = came; list[@"code"] = code; list[@"links"] = @[];
    return list;
}
static void keep(NSURL *package, NSDictionary *list) {
    NSError *e = nil;
    NSData *d = [NSPropertyListSerialization dataWithPropertyList:list format:NSPropertyListBinaryFormat_v1_0 options:0 error:&e];
    if (![d writeToURL:listOf(package) options:NSDataWritingAtomic error:&e]) fprintf(stderr, "Transplant library: the list of a Mac game's files was not written: %s\n", e.localizedDescription.UTF8String);
}
void daisy_mac_came(NSURL *package) { keep(package, cameWith(package)); }

static BOOL lost(NSString *what, const char *how) { fprintf(stderr, "Transplant library: %s of a Mac game was not %s: %s\n", what.UTF8String, how, strerror(errno)); return NO; }
static void parents(NSString *at) { [fm() createDirectoryAtPath:at.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil]; }
/* Beside its place first, so that a copy that is cut off takes nothing away. */
static BOOL copy(NSString *from, NSString *to, NSString *what) {
    NSString *half = [to stringByAppendingString:@".daisy-tmp"];
    parents(to);
    if (!copyfile(from.fileSystemRepresentation, half.fileSystemRepresentation, NULL, COPYFILE_DATA | COPYFILE_STAT | COPYFILE_CLONE_FORCE) ||
        !copyfile(from.fileSystemRepresentation, half.fileSystemRepresentation, NULL, COPYFILE_DATA | COPYFILE_STAT))
        if (!rename(half.fileSystemRepresentation, to.fileSystemRepresentation)) return YES;
    int why = errno;
    unlink(half.fileSystemRepresentation);
    errno = why;
    return lost(what, "copied");
}
/* What the game made goes over what is kept: it took the place of a link there. A folder joins one that is kept. */
static BOOL move(NSString *from, NSString *to, NSString *what) {
    if ([is(from) isEqual:@"folder"] && [is(to) isEqual:@"folder"]) {
        BOOL all = YES;
        for (NSString *n in inside(from)) all = move(in(from, n), in(to, n), in(what, n)) && all;
        return all && !rmdir(from.fileSystemRepresentation);
    }
    parents(to);
    if ([is(from) isEqual:@"folder"] != [is(to) isEqual:@"folder"] && is(to)) {      // one of them is a folder, and rename does not take that
        NSString *aside = [to stringByAppendingFormat:@" (%@)", [NSUUID.UUID.UUIDString substringToIndex:8]];
        if (rename(to.fileSystemRepresentation, aside.fileSystemRepresentation)) return lost(what, "kept");
    }
    return !rename(from.fileSystemRepresentation, to.fileSystemRepresentation) || lost(what, "kept");
}

static void collect(NSString *top, NSString *saved, NSString *path, NSMutableDictionary *came, NSSet *code) {
    for (NSString *n in inside(in(top, path))) @autoreleasepool {
        NSString *p = in(path, n), *at = in(top, p);
        id what = is(at), was = came[p];
        if (!what || [what isEqual:@"link"] || [n hasSuffix:@".daisy-tmp"] || [n isEqual:@".DS_Store"]) continue;
        if (!was) move(at, in(saved, p), p);
        else if ([what isEqual:@"folder"]) collect(top, saved, p, came, code);
        else if (![code containsObject:p] && ![what isEqual:was] && copy(at, in(saved, p), p)) came[p] = what;      // it came with the game, which goes on needing it
    }
}
void daisy_mac_collect(NSURL *package, NSURL *root, NSURL *like) {
    NSString *top = [package.path stringByAppendingPathComponent:@"Mac"], *saved = [root.path stringByAppendingPathComponent:kept];
    NSMutableDictionary *list = [NSMutableDictionary dictionaryWithContentsOfURL:listOf(package)];
    if (![list[@"came"] isKindOfClass:NSDictionary.class]) {
        if (!like) return;
        list = cameWith(package);                       // an app before this one put it there: what the new version does not have is the game's
        NSDictionary *new = cameWith(like)[@"came"];
        for (NSString *p in [list[@"came"] allKeys]) if (!new[p]) [list[@"came"] removeObjectForKey:p];
    }
    NSMutableDictionary *came = [list[@"came"] mutableCopy];
    for (NSString *p in list[@"links"]) if (!is(in(top, p))) [fm() removeItemAtPath:in(saved, p) error:nil];           // the game deleted it
    collect(top, saved, @"", came, [NSSet setWithArray:list[@"code"] ?: @[]]);
    list[@"came"] = came;
    list[@"links"] = @[];
    if (!like) keep(package, list);
}

static void place(NSString *top, NSString *saved, NSString *path, NSMutableDictionary *came, NSSet *code, NSMutableArray *links) {
    for (NSString *n in inside(in(saved, path))) @autoreleasepool {
        NSString *p = in(path, n), *at = in(top, p), *from = in(saved, p);
        id there = is(at), what = is(from);
        if ([there isEqual:@"link"] && ours(at)) { unlink(at.fileSystemRepresentation); there = nil; }                   // the app's folders have new names after an update
        if (!there) { if (symlink(from.fileSystemRepresentation, at.fileSystemRepresentation)) lost(p, "linked"); else [links addObject:p]; }
        else if ([there isEqual:@"folder"] && [what isEqual:@"folder"]) place(top, saved, p, came, code, links);
        else if ([there isKindOfClass:NSArray.class] && [what isKindOfClass:NSArray.class] && ![code containsObject:p]) {
            if (![there isEqual:what] && copy(from, at, p)) came[p] = is(at);
        } else fprintf(stderr, "Transplant library: %s of a Mac game is something else in this version\n", p.UTF8String);
    }
}
/* Links to what is not kept any more, after its saves were deleted or replaced. */
static void unlinkOld(NSString *top, NSString *path) {
    for (NSString *n in inside(in(top, path))) @autoreleasepool {
        NSString *p = in(path, n), *at = in(top, p);
        id what = is(at);
        if ([what isEqual:@"folder"]) unlinkOld(top, p);
        else if ([what isEqual:@"link"] && ours(at)) unlink(at.fileSystemRepresentation);
    }
}
void daisy_mac_place(NSURL *package, NSURL *root) {
    NSString *top = [package.path stringByAppendingPathComponent:@"Mac"], *saved = [root.path stringByAppendingPathComponent:kept];
    NSMutableDictionary *list = [NSMutableDictionary dictionaryWithContentsOfURL:listOf(package)];
    if (![list[@"came"] isKindOfClass:NSDictionary.class]) return;
    NSMutableDictionary *came = [list[@"came"] mutableCopy];
    NSMutableArray *links = [NSMutableArray array];
    unlinkOld(top, @"");
    place(top, saved, @"", came, [NSSet setWithArray:list[@"code"] ?: @[]], links);
    list[@"came"] = came;
    list[@"links"] = links;
    keep(package, list);
}
