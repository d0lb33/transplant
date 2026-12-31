// The checks of test_file_panel.py, which puts the code of the three paths where their names stand.
#undef NDEBUG
#include <assert.h>
#define FILE_PANEL TestPanel
#import "runtime/file_panel.h"
#if __has_feature(objc_arc)
#define retain self
#define release self
#endif

static NSArray *chosen, *askedFor; static NSString *named; static BOOL saved, several;
static NSArray *answer(id over, BOOL save, BOOL many, BOOL folder, NSArray *endings, NSString *name) {
    askedFor = PANEL_KEEP(endings); named = PANEL_KEEP(name); saved = save; several = many;
    NSMutableArray *u = [NSMutableArray array];
    for (NSString *p in chosen) [u addObject:[NSURL fileURLWithPath:p]];
    return u.count ? u : nil;
}
#define panel_ask answer

// ---- 32-bit
static char mem[1 << 20]; static UIView *g_root_view;
#define P(x) ((void *)(mem + (uint32_t)(x)))
static uint32_t wlen(const uint16_t *w) { uint32_t n = 0; while (w[n]) n++; return n; }
static NSString *wideText(uint32_t p, int32_t n) { return [NSString stringWithCharacters:P(p) length:wlen(P(p))]; }
static NSString *ansiText(uint32_t p, int32_t n) { return [NSString stringWithUTF8String:P(p)]; }

CHOOSE32

static const char *pe2_root = "/games/one";
WIN2HOST

// ---- 64-bit
#define W64(dll, name, r, ...) static r name(__VA_ARGS__)
#define P64(p, o) (*(void **)((uint8_t *)(p) + (o)))
#define I32(p, o) (*(int *)((uint8_t *)(p) + (o)))
static NSString *ns(const uint16_t *s) { return [NSString stringWithCharacters:s length:wlen(s)]; }
static uint16_t *w16(const char *s) { if (!s) return 0; NSString *t = [NSString stringWithUTF8String:s]; uint16_t *o = calloc(t.length + 1, 2); [t getCharacters:o range:NSMakeRange(0, t.length)]; return o; }
static NSArray *g_endings; static NSString *g_ending;
static NSArray *file_endings(NSArray *f) { return panel_filter(f); }
static NSURL *macdir(const uint16_t *s) { return nil; }
#ifdef __OBJC__
WINPATH64
#endif
static NSArray *filepanel(int save, int multi, int folder, NSString *title, NSURL *dir, NSString *name) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *p in panel_paths(answer(nil, save, multi, folder, g_endings, panel_name(name, g_ending.length ? g_ending : g_endings.firstObject)))) [out addObject:winpath(p)];
    return out.count ? out : nil;
}
OFN64

static void put(uint32_t at, const char *s, int n, BOOL wide) { for (int i = 0; i < n; i++) if (wide) ((uint16_t *)P(at))[i] = (uint8_t)s[i]; else ((char *)P(at))[i] = s[i]; }
static const char filter[] = "Saves\0*.CPS;*.stm\0Text\0*.txt\0", every[] = "Saves\0*.cps\0All\0*.*\0";

static void in32(BOOL wide) {
    uint32_t o[19] = {76};
    o[3] = 1000; put(1000, filter, sizeof filter, wide); o[7] = 5000; o[8] = 260; memset(P(5000), 0, 600); o[9] = 7000; o[10] = 64; o[13] = 0;
    NSString *(^text)(uint32_t) = ^(uint32_t p) { return wide ? wideText(p, -1) : ansiText(p, -1); };
    chosen = nil; assert(!chooseFile(o, wide, NO) && !*(char *)P(5000));                                  // cancelled
    assert([askedFor isEqual:(@[@"cps", @"stm", @"txt"])] && !saved && !several);
    chosen = @[@"/private/var/Shared/A Folder/my.save.cps"]; assert(chooseFile(o, wide, NO) == 1);
    assert([text(5000) isEqual:@"Z:\\private\\var\\Shared\\A Folder\\my.save.cps"] && [text(7000) isEqual:@"my.save.cps"]);
    int at = ((uint16_t *)o)[28], end = ((uint16_t *)o)[29]; assert([[text(5000) substringFromIndex:at] isEqual:@"my.save.cps"] && [[text(5000) substringFromIndex:end] isEqual:@"cps"]);
    char *host = win2host_raw(text(5000).UTF8String); assert(!strcmp(host, "/private/var/Shared/A Folder/my.save.cps"));     // and it opens
    o[8] = 10; assert(!chooseFile(o, wide, NO)); o[8] = 260;                                               // no room
    o[13] = 0x200; chosen = @[@"/a/b/1.cps", @"/a/b/2.cps", @"/c/3.cps"]; assert(chooseFile(o, wide, NO) == 1 && several);
    uint32_t p = 5000, unit = wide ? 2 : 1; NSMutableArray *got = [NSMutableArray array];
    while (wide ? *(uint16_t *)P(p) : *(char *)P(p)) { NSString *s = text(p); [got addObject:s]; p += (s.length + 1) * unit; }
    assert([got isEqual:(@[@"Z:\\a\\b", @"1.cps", @"2.cps"])]);
    o[3] = 2000; put(2000, every, sizeof every, wide); o[13] = 0; o[15] = 9000; put(9000, "stm", 4, wide); put(5000, "C:\\Saves\\best", 14, wide);
    chosen = @[@"/a/best.stm"]; assert(chooseFile(o, wide, YES) == 1 && saved && [named isEqual:@"best.stm"] && !askedFor.count);
    o[3] = o[15] = 0; put(5000, "", 1, wide); chosen = nil; chooseFile(o, wide, YES); assert([named isEqual:@"Untitled"]);
}
static void in64(BOOL wide) {
    uint8_t o[152] = {152}; char f[2000] = {0}, t[200] = {0}, flt[200], all[200]; void *q;
    #define SET(at, v) (q = (v), memcpy(o + at, &q, 8))
    for (int i = 0; i < sizeof filter; i++) if (wide) ((uint16_t *)flt)[i] = filter[i]; else flt[i] = filter[i];
    int n = 260; SET(24, flt); SET(48, f); memcpy(o + 56, &n, 4); SET(64, t); n = 64; memcpy(o + 72, &n, 4);
    int (*open)(uint8_t *) = wide ? GetOpenFileNameW : GetOpenFileNameA, (*save)(uint8_t *) = wide ? GetSaveFileNameW : GetSaveFileNameA;
    NSString *(^text)(void *) = ^(void *p) { return wide ? ns(p) : [NSString stringWithUTF8String:p]; };
    chosen = nil; assert(!open(o) && !f[0] && [askedFor isEqual:(@[@"cps", @"stm", @"txt"])]);
    chosen = @[@"/private/x/one.cps"]; assert(open(o) == 1 && [text(f) isEqual:@"C:\\private\\x\\one.cps"] && [text(t) isEqual:@"one.cps"]);
    assert([[text(f) substringFromIndex:*(uint16_t *)(o + 100)] isEqual:@"one.cps"] && [[text(f) substringFromIndex:*(uint16_t *)(o + 102)] isEqual:@"cps"]);
    int flags = 0x200; memcpy(o + 96, &flags, 4); chosen = @[@"/x/1.cps", @"/x/2.cps"]; assert(open(o) == 1 && several);
    char *p = f; NSMutableArray *got = [NSMutableArray array];
    while (wide ? *(uint16_t *)p : *p) { NSString *s = text(p); [got addObject:s]; p += (s.length + 1) * (wide ? 2 : 1); }
    assert([got isEqual:(@[@"C:\\x", @"1.cps", @"2.cps"])]);
    flags = 0; memcpy(o + 96, &flags, 4); uint16_t we[4] = {'s', 't', 'm'}; SET(104, wide ? (void *)we : "stm"); memset(f, 0, sizeof f);
    chosen = @[@"/x/a.stm"]; assert(save(o) == 1 && saved && [named isEqual:@"Untitled.stm"]);
}
int main(void) { @autoreleasepool {
    assert([panel_endings(@[@"*.txt; *.Doc", @"*.txt"]) isEqual:(@[@"txt", @"doc"])] && !panel_endings(@[@"*.txt;*.*"]).count && !panel_endings(@[@"*"]).count && !panel_endings(@[]).count && !panel_endings(@[@"*.t?t"]).count);
    assert([panel_name(@"C:\\a\\b.txt", @"cps") isEqual:@"b.txt"] && [panel_name(@"b", @".cps") isEqual:@"b.cps"] && [panel_name(nil, nil) isEqual:@"Untitled"] && [panel_name(@"..", nil) isEqual:@"Untitled"]);
    assert([panel_types(@[], NO) isEqual:@[UTTypeItem]] && [panel_types(@[@"txt"], NO) containsObject:UTTypePlainText] && panel_types(@[@"cps"], NO).count && [panel_types(@[], YES) isEqual:@[UTTypeFolder]]);
    assert([panel_types(@[@"cps"], NO) isEqual:@[[UTType typeWithFilenameExtension:@"cps"]]]);              // the kind that such a file has
    NSURL *d = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]]; [NSFileManager.defaultManager createDirectoryAtURL:d withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *n in @[@"a.cps", @"a 2.cps", @"b"]) [[NSData data] writeToURL:[d URLByAppendingPathComponent:n] atomically:NO];
    assert([panel_free(d, @"a.cps").lastPathComponent isEqual:@"a 3.cps"] && [panel_free(d, @"b").lastPathComponent isEqual:@"b 2"] && [panel_free(d, @"c.cps").lastPathComponent isEqual:@"c.cps"]);
    [NSFileManager.defaultManager removeItemAtURL:d error:nil];
    assert(!panel_held()); __block int held = -1;                   // free, and held by a block
    dispatch_async(dispatch_get_main_queue(), ^{ held = panel_held(); }); while (held < 0) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, true); assert(held == 1);
    __block int ends = 0; TestPanel *p = [TestPanel new]; p.done = ^(NSArray *u) { ends++; }; [p documentPickerWasCancelled:nil]; [p documentPicker:nil didPickDocumentsAtURLs:@[]]; assert(ends == 1);
    char *host = win2host_raw("C:\\saves\\a.txt"); assert(!strcmp(host, "/games/one/saves/a.txt"));
    in32(YES); in32(NO); in64(YES); in64(NO);
    puts("ok");
} }
