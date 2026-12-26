/* game_move move <root> <manifest> <folder or -> [shared] [cancel=<bytes>] | settle <root> <manifest> | state <root> <manifest> | import <root> <manifest> <zip or folder> <stream 0/1> | read <root> <manifest> <path>
 * Documents is $DAISY_TEST_DOCUMENTS. */
#import "GameMove.h"
#import "GameSource.h"
#import "zip_stream.h"
#include "ZipFS.h"
#undef open
#undef read
#undef close
#import <objc/runtime.h>
@interface NSFileManager (Test) @end
@implementation NSFileManager (Test)
- (NSArray<NSURL *> *)test_URLsForDirectory:(NSSearchPathDirectory)d inDomains:(NSSearchPathDomainMask)m {
    return d == NSDocumentDirectory ? @[[NSURL fileURLWithPath:@(getenv("DAISY_TEST_DOCUMENTS")) isDirectory:YES]] : [self test_URLsForDirectory:d inDomains:m];
}
@end
int main(int c, char **a) { @autoreleasepool {
    method_exchangeImplementations(class_getInstanceMethod(NSFileManager.class, @selector(URLsForDirectory:inDomains:)), class_getInstanceMethod(NSFileManager.class, @selector(test_URLsForDirectory:inDomains:)));
    NSURL *root = [NSURL fileURLWithPath:@(a[2]) isDirectory:YES], *manifest = [NSURL fileURLWithPath:@(a[3])];
    NSError *e = nil;
    DaisyGameSource *source = [[DaisyGameSource alloc] initWithRoot:root];
    DaisyGameFiles *files = [[DaisyGameFiles alloc] initWithManifest:manifest root:root];
    if (!strcmp(a[1], "move")) {
        unsigned long long limit = ~0ull;
        BOOL shared = NO;
        for (int i = 5; i < c; i++) { if (!strcmp(a[i], "shared")) shared = YES; else sscanf(a[i], "cancel=%llu", &limit); }
        NSString *stayed = nil;
        BOOL ok = daisy_files_move(root, manifest, @"Paddle: The Game", strcmp(a[4], "-") ? [NSURL fileURLWithPath:@(a[4]) isDirectory:YES] : nil, shared, &stayed,
                                   ^BOOL(NSString *s, unsigned long long done, unsigned long long total) { (void)s; if (done > total) abort(); return done <= limit; }, &e);
        printf("%s\n", ok ? stayed ? [@"stayed: " stringByAppendingString:stayed].UTF8String : "moved" : e.localizedDescription.UTF8String);
        return !ok;
    }
    if (!strcmp(a[1], "settle")) { daisy_files_settle(root, manifest); return 0; }
    if (!strcmp(a[1], "import")) {
        files.streaming = atoi(a[5]);
        NSURL *from = [NSURL fileURLWithPath:@(a[4])];
        if (![files importFrom:from progress:nil error:&e] || (files.streaming && ![source remember:from error:&e])) { puts(e.localizedDescription.UTF8String); return 1; }
        return 0;
    }
    if (!strcmp(a[1], "state")) {
        NSURL *u = [files usesZip] ? [source open] : nil;
        printf("%s\n%s\n%s\n", ![files usesZip] ? "unpacked" : u ? "zip" : "away", source.place.UTF8String ?: "-", u.path.UTF8String ?: source.name.UTF8String ?: "-");
        return 0;
    }
    if (!strcmp(a[1], "read")) {                             // as the game does
        if ([files usesZip] && ![files mount:[source open] error:&e]) { puts(e.localizedDescription.UTF8String); return 1; }
        int fd = daisy_zip_open([root URLByAppendingPathComponent:[@"data/" stringByAppendingString:@(a[4])]].fileSystemRepresentation, O_RDONLY);
        static char b[1 << 16];
        for (ssize_t n; (n = daisy_zip_read(fd, b, sizeof b)) > 0;) fwrite(b, 1, (size_t)n, stdout);
        return fd < 0;
    }
    return 2;
} }
