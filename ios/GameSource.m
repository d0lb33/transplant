#import "GameSource.h"
#import <TargetConditionals.h>

#if TARGET_OS_MACCATALYST
enum { MAKE_FOLDER = NSURLBookmarkCreationWithSecurityScope, MAKE = NSURLBookmarkCreationWithSecurityScope | NSURLBookmarkCreationSecurityScopeAllowOnlyReadAccess, RESOLVE = NSURLBookmarkResolutionWithSecurityScope };
#else
enum { MAKE_FOLDER = 0, MAKE = 0, RESOLVE = 0 };                           /* a picked file's bookmark carries its permission by itself */
#endif

static NSURL *documents(void) {
    return [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
}

@implementation DaisyGameSource {
    NSURL *_file, *_root, *_open;
    NSDictionary *_saved;                                 /* name, place, and local (in Documents) or bookmark */
}
- (instancetype)initWithRoot:(NSURL *)root {
    if (!(self = [super init])) return nil;
    _root = root;
    _file = [root URLByAppendingPathComponent:@".daisy-zip.plist"];
    _saved = [NSDictionary dictionaryWithContentsOfURL:_file error:nil];
    return self;
}
- (instancetype)initWithSaved:(NSDictionary *)saved { if ((self = [super init])) _saved = saved; return self; }
- (void)dealloc { [_open stopAccessingSecurityScopedResource]; }
- (NSString *)name { @synchronized (self) { return _saved[@"name"]; } }
- (NSString *)place { @synchronized (self) { return _saved[@"place"]; } }

- (NSString *)moved { @synchronized (self) { return _saved[@"moved"]; } }
- (NSDictionary *)saved { @synchronized (self) { return _saved; } }
- (NSDictionary *)folderNote { @synchronized (self) { return _saved[@"local"] ? @{@"local": @YES} : _saved[@"folder"] ? @{@"folder": _saved[@"folder"]} : nil; } }
+ (NSURL *)given {
#if TARGET_OS_MACCATALYST
    /* An ordinary bookmark carries its maker's permission for the file, which the sandbox of this app takes over. */
    const char *text = getenv("DAISY_GAME_FILES");
    NSData *mark = text ? [[NSData alloc] initWithBase64EncodedString:@(text) options:0] : nil;
    NSURL *u = mark.length ? [NSURL URLByResolvingBookmarkData:mark options:NSURLBookmarkResolutionWithoutUI | NSURLBookmarkResolutionWithoutMounting relativeToURL:nil bookmarkDataIsStale:NULL error:nil] : nil;
    unsetenv("DAISY_GAME_FILES");
    if (!u) return nil;
    [u startAccessingSecurityScopedResource];
    return [NSFileManager.defaultManager isReadableFileAtPath:u.path] ? u : nil;
#else
    return nil;
#endif
}
+ (NSData *)bookmarkOfFolder:(NSURL *)folder error:(NSError **)error { return [folder bookmarkDataWithOptions:MAKE_FOLDER includingResourceValuesForKeys:nil relativeToURL:nil error:error]; }
+ (NSURL *)folderOfBookmark:(NSData *)bookmark scoped:(BOOL *)scoped {
    if (![bookmark isKindOfClass:NSData.class]) return nil;
    BOOL stale = NO;
    NSURL *u = [NSURL URLByResolvingBookmarkData:bookmark options:RESOLVE | NSURLBookmarkResolutionWithoutUI | NSURLBookmarkResolutionWithoutMounting relativeToURL:nil bookmarkDataIsStale:&stale error:nil];
    if (!u) return nil;
    *scoped = [u startAccessingSecurityScopedResource];
    if ([NSFileManager.defaultManager isReadableFileAtPath:u.path]) return u;
    if (*scoped) [u stopAccessingSecurityScopedResource];
    return nil;
}
- (BOOL)keep:(NSURL *)zip as:(NSMutableDictionary *)d error:(NSError **)error {
    id theirs = nil, ours = nil;
    NSString *drive = nil;
    [zip getResourceValue:&theirs forKey:NSURLVolumeIdentifierKey error:nil];
    [_root getResourceValue:&ours forKey:NSURLVolumeIdentifierKey error:nil];
    if (theirs && ours && ![theirs isEqual:ours]) {
        [zip getResourceValue:&drive forKey:NSURLVolumeLocalizedNameKey error:nil];
        d[@"place"] = drive.length ? drive : @"an external drive";
    }
    if (![d writeToURL:_file error:error]) return NO;
    _saved = d;
    return YES;
}
- (BOOL)remember:(NSURL *)zip in:(NSDictionary *)place moved:(NSString *)moved error:(NSError **)error {
    @synchronized (self) {
        NSMutableDictionary *d = [@{@"name": zip.lastPathComponent, @"moved": moved} mutableCopy];
        if (place[@"local"]) {
            d[@"local"] = zip.lastPathComponent;
            [zip setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
        } else d[@"folder"] = place[@"folder"];
        return [self keep:zip as:d error:error];
    }
}

- (NSURL *)open {
    @synchronized (self) {
        if (!_saved) return nil;
        if (_saved[@"local"]) {
            NSURL *u = [documents() URLByAppendingPathComponent:_saved[@"local"]];
            return [NSFileManager.defaultManager isReadableFileAtPath:u.path] ? u : nil;
        }
        if (_saved[@"folder"]) {
            BOOL scoped = NO;
            NSURL *folder = [DaisyGameSource folderOfBookmark:_saved[@"folder"] scoped:&scoped], *zip = [folder URLByAppendingPathComponent:_saved[@"name"]];
            if (folder && ![NSFileManager.defaultManager isReadableFileAtPath:zip.path]) { if (scoped) [folder stopAccessingSecurityScopedResource]; return nil; }
            if (!folder) return nil;
            NSURL *was = _open;
            _open = scoped ? folder : nil;
            [was stopAccessingSecurityScopedResource];
            return zip;
        }
        BOOL stale = NO;
        NSURL *u = [NSURL URLByResolvingBookmarkData:_saved[@"bookmark"] options:RESOLVE | NSURLBookmarkResolutionWithoutUI | NSURLBookmarkResolutionWithoutMounting
                                       relativeToURL:nil bookmarkDataIsStale:&stale error:nil];
        if (!u) return nil;
        BOOL scoped = [u startAccessingSecurityScopedResource];
        if (![NSFileManager.defaultManager isReadableFileAtPath:u.path]) {
            if (scoped) [u stopAccessingSecurityScopedResource];
            return nil;
        }
        /* The access stays for as long as the game reads the file. */
        NSURL *was = _open;
        _open = scoped ? u : nil;
        [was stopAccessingSecurityScopedResource];
        if (stale) [self remember:u error:nil];
        return u;
    }
}

- (BOOL)remember:(NSURL *)zip error:(NSError **)error {
    @synchronized (self) {
        NSMutableDictionary *d = [NSMutableDictionary dictionaryWithObject:zip.lastPathComponent forKey:@"name"];
        NSURL *folder = zip.URLByDeletingLastPathComponent.URLByResolvingSymlinksInPath;
        if ([folder isEqual:documents().URLByResolvingSymlinksInPath]) {
            d[@"local"] = zip.lastPathComponent;
            [zip setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];   /* it is the installed game now */
        } else {
            NSData *b = [zip bookmarkDataWithOptions:MAKE includingResourceValuesForKeys:nil relativeToURL:nil error:error];
            if (!b) return NO;
            d[@"bookmark"] = b;
        }
        return [self keep:zip as:d error:error];
    }
}
- (unsigned long long)size {
    NSNumber *n = nil;
    [self.open getResourceValue:&n forKey:NSURLTotalFileAllocatedSizeKey error:nil];
    return n.unsignedLongLongValue;
}
- (void)forget {
    @synchronized (self) {
        _saved = nil;
        [_open stopAccessingSecurityScopedResource];
        _open = nil;
        [NSFileManager.defaultManager removeItemAtURL:_file error:nil];
    }
}
@end
