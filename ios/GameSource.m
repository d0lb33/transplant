#import "GameSource.h"
#import <TargetConditionals.h>

#if TARGET_OS_MACCATALYST
enum { MAKE = NSURLBookmarkCreationWithSecurityScope | NSURLBookmarkCreationSecurityScopeAllowOnlyReadAccess, RESOLVE = NSURLBookmarkResolutionWithSecurityScope };
#else
enum { MAKE = 0, RESOLVE = 0 };                           /* a picked file's bookmark carries its permission by itself */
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
- (void)dealloc { [_open stopAccessingSecurityScopedResource]; }
- (NSString *)name { @synchronized (self) { return _saved[@"name"]; } }
- (NSString *)place { @synchronized (self) { return _saved[@"place"]; } }

- (NSURL *)open {
    @synchronized (self) {
        if (!_saved) return nil;
        if (_saved[@"local"]) {
            NSURL *u = [documents() URLByAppendingPathComponent:_saved[@"local"]];
            return [NSFileManager.defaultManager isReadableFileAtPath:u.path] ? u : nil;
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
        id theirs = nil, ours = nil;
        NSString *drive = nil;
        [zip getResourceValue:&theirs forKey:NSURLVolumeIdentifierKey error:nil];
        [_root getResourceValue:&ours forKey:NSURLVolumeIdentifierKey error:nil];
        if (theirs && ours && ![theirs isEqual:ours]) {
            [zip getResourceValue:&drive forKey:NSURLVolumeLocalizedNameKey error:nil];
            d[@"place"] = drive.length ? drive : @"an external drive";
        }
        _saved = d;
        return [d writeToURL:_file error:error];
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
