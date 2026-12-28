#include "../runtime/game_variant64.h"
#import "Library.h"
#import "GameSign.h"
#import "LaunchOptions.h"
#import "daisy_ios.h"
#import "game_import.h"
#import "GameSource.h"
#import "GameMove.h"
#import "Launcher.h"
#import "Saves.h"
#import "MacFiles.h"
#import "ControlsUI.h"
#import "Engine64.h"
#import "MacControls.h"
#import "PerfMonitor.h"
#include <dlfcn.h>
#include <fcntl.h>
#include <unistd.h>
#undef mainBundle

// ---------------------------------------------------------------- what the runtime knows of the game

static const pe2_modreg noModules[1];
static const pe2_apiarg noArgs[1];
static const uint32_t zero;
static const char *transplant = "Transplant", *nothing = "";
const pe2_modreg (*daisy_modules_at)[] = (const void *)&noModules;
const pe2_apiarg (*daisy_api_args_at)[] = (const void *)&noArgs;
const uint32_t *daisy_napi_args_at = &zero, *daisy_steam_appid_at = &zero;
const char **daisy_program_exe_at = &nothing, **daisy_app_name_at = &transplant, **daisy_movies_dir_at = &nothing,
           **daisy_bundle_id_at = &nothing, **daisy_args_at = &nothing;
extern void *daisy_ways_at;
BOOL daisy_wide;
#if TARGET_OS_MACCATALYST
const DaisyEngine64 daisy_engine64;                         // a 64-bit game runs on a Mac without this app (tools/daisy64.py)
#endif

extern void a64_leave(void), a64_safepoint(void), a64_spin(void), a64_unimpl(void), a64_trap(void), a64_cpuid(void), a64_rdtsc(void);

static NSBundle *chosenGame;
static NSUserDefaults *chosenSettings;
@implementation NSBundle (DaisyLibrary)
+ (NSBundle *)daisyGameBundle { return chosenGame ?: NSBundle.mainBundle; }
@end
NSUserDefaults *daisy_game_defaults(void) { return chosenSettings ?: NSUserDefaults.standardUserDefaults; }

static NSString *running;
static BOOL ended, spent;

static NSError *fail(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static NSError *fail(NSString *format, ...) {
    va_list ap;
    va_start(ap, format);
    NSString *s = [[NSString alloc] initWithFormat:format arguments:ap];
    va_end(ap);
    return [NSError errorWithDomain:@"TransplantLibrary" code:1 userInfo:@{NSLocalizedDescriptionKey: s}];
}

// ---------------------------------------------------------------- the games that are here

static NSFileManager *fm(void) { return NSFileManager.defaultManager; }
static NSURL *under(NSString *folder) {
    NSURL *u = [[fm() URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:folder isDirectory:YES];
    [fm() createDirectoryAtURL:u withIntermediateDirectories:YES attributes:nil error:nil];
    return u;
}
static NSURL *packages(void) {
    const char *test = getenv("PE2_PACKAGES");      // a test has games that are unpacked and signed already
    return test ? [NSURL fileURLWithPath:@(test) isDirectory:YES] : under(@"Library");
}
static NSURL *rootOf(NSString *ident) { return [under(@"Games") URLByAppendingPathComponent:ident ?: @"none" isDirectory:YES]; }
NSURL *daisy_library_root(void) { return rootOf(chosenGame.bundleIdentifier); }
static NSURL *libraryOf(NSURL *game) { return [game URLByAppendingPathComponent:@"game.dylib"]; }
/* The images of a 64-bit game's modules lie beside its library, not in it, in a package that says so (tools/build_library.py). */
static NSURL *imagesOf(NSURL *game) { return [game URLByAppendingPathComponent:@"modules.img"]; }
static BOOL imagesApart(NSDictionary *info) {
    NSString *abi = info[@"TransplantABI"];
    return [abi isKindOfClass:NSString.class] && [abi hasSuffix:@"-img1"];
}
static NSDictionary *infoOf(NSURL *game);
static NSString *text(NSDictionary *info, NSString *key);
static BOOL macPackage(NSDictionary *info) {
    NSString *abi = info[@"TransplantABI"];
    return [abi isKindOfClass:NSString.class] && [abi hasSuffix:@"-mac2"];
}
/* What such a package names as its code. A name that leaves the package counts for nothing. */
static NSArray<NSString *> *macCode(NSDictionary *info) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *name in [info[@"TransplantCode"] isKindOfClass:NSArray.class] ? info[@"TransplantCode"] : @[])
        if ([name isKindOfClass:NSString.class] && name.length && ![name hasPrefix:@"/"] && ![name.pathComponents containsObject:@".."]) [all addObject:name];
    return all;
}
static BOOL macComplete(NSURL *game, NSDictionary *info) {
    NSArray *code = macCode(info);
    if (![code containsObject:@"game.dylib"] || !text(info, @"TransplantProgram") || ![code containsObject:info[@"TransplantProgram"]] || !text(info, @"TransplantApp")) return NO;
    for (NSString *name in code) if (![fm() fileExistsAtPath:[game URLByAppendingPathComponent:name].path]) return NO;
    return YES;
}
/* All the code of a package: the game, and the launcher that comes before it if it has one (ios/GuestHost.h). */
static NSArray<NSURL *> *codeOf(NSURL *game) {
    NSDictionary *info = infoOf(game);
    if (macPackage(info)) {                         // every program and library that a Mac game brings (tools/mac_port.py)
        NSMutableArray *all = [NSMutableArray arrayWithObject:libraryOf(game)];
        for (NSString *name in macCode(info)) if (![name isEqual:@"game.dylib"]) [all addObject:[game URLByAppendingPathComponent:name]];
        return all;
    }
    NSURL *launcher = [game URLByAppendingPathComponent:@"Frameworks/GuestLauncher.dylib"];
    return [NSFileManager.defaultManager fileExistsAtPath:launcher.path] ? @[libraryOf(game), launcher] : @[libraryOf(game)];
}
static BOOL isSigned(NSURL *game) {
    for (NSURL *u in codeOf(game)) if (!daisy_signed(u)) return NO;
    return YES;
}
/* The app holds nearly all the free addresses of an iPhone for 64-bit games. This gives some back while a library is loaded. */
static void room(NSURL *lib) {
    if (!daisy_engine64.room) return;
    NSNumber *size = nil;
    if (lib) [lib getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
    daisy_engine64.room(lib ? size.unsignedLongLongValue : 0);
}
static BOOL signAll(NSURL *game, NSString *ident, NSError **error) {
    NSArray<NSURL *> *all = codeOf(game);
    BOOL mac = macPackage(infoOf(game));
    for (NSURL *u in all) {
        if (daisy_signed(u)) continue;
        BOOL ok = daisy_sign(u, u == all.firstObject ? ident : [ident stringByAppendingFormat:mac ? @".mac%lu" : @".launcher", (unsigned long)[all indexOfObject:u]], error);
        if (!ok) return NO;
    }
    return YES;
}

static NSDictionary *infoOf(NSURL *game) { return [NSDictionary dictionaryWithContentsOfURL:[game URLByAppendingPathComponent:@"Info.plist"]]; }
static NSString *text(NSDictionary *info, NSString *key) { return [info[key] isKindOfClass:NSString.class] ? info[key] : nil; }
/* The versions of packages that fit this app: its own and older ones that differ in nothing a game notices (runtime/library_version.json). */
#ifndef DAISY_ABI_FITS
#define DAISY_ABI_FITS DAISY_ABI
#endif
static BOOL fits(uint64_t abi) {
    static const uint64_t known[] = {DAISY_ABI_FITS};
    for (size_t i = 0; i < sizeof known / sizeof *known; i++) if (known[i] == abi) return YES;
    return NO;
}
BOOL daisy_library_accepts(NSString *abi) {
    NSString *kind = abi.length > 16 ? [abi substringFromIndex:16] : @"";
    if (abi.length < 16 || !([kind isEqual:@""] || [kind isEqual:@"-mac2"] || [kind isEqual:@"-img1"])) return NO;
    NSString *number = [abi substringToIndex:16]; uint64_t v = strtoull(number.UTF8String, NULL, 16);
    return [number isEqual:[NSString stringWithFormat:@"%016llx", (unsigned long long)v]] && fits(v);
}
/* nil, or why this version of Transplant can not run the game. */
static NSString *mismatch(NSDictionary *info) {
#if TARGET_OS_SIMULATOR
    NSString *sdk = @"iphonesimulator";
#elif TARGET_OS_MACCATALYST
    NSString *sdk = @"maccatalyst";
#else
    NSString *sdk = @"iphoneos";
#endif
    if (![text(info, @"TransplantSDK") isEqual:sdk]) return @"It was made for another kind of device.";
    return daisy_library_accepts(text(info, @"TransplantABI")) ? nil : @"It was made for another version of Transplant. Build its package again with the tools of this version.";
}

static NSUserDefaults *settingsOf(NSString *ident) { return [[NSUserDefaults alloc] initWithSuiteName:[@"game." stringByAppendingString:ident]]; }
/* The game's EXE, by which some games are known (ios/ControlProfiles.m). A package from before it was noted has it in its list of files,
 * which can have 60,000 of them, so it is looked for once and not on the main queue. nil: nobody has looked yet. */
static NSString *programOf(NSDictionary *info) { return text(info, DaisyProgramKey) ?: [settingsOf(text(info, @"CFBundleIdentifier") ?: @"none") stringForKey:DaisyProgramKey]; }
static void learnProgram(NSURL *folder) {
    NSDictionary *info = infoOf(folder);
    NSString *ident = text(info, @"CFBundleIdentifier"), *found = nil;
    if (!ident || programOf(info)) return;
    NSDictionary *list = [NSDictionary dictionaryWithContentsOfURL:[folder URLByAppendingPathComponent:@"GameFiles.plist"]];
    for (NSDictionary *f in [list[@"files"] isKindOfClass:NSArray.class] ? list[@"files"] : @[]) {
        if (![f isKindOfClass:NSDictionary.class] || ![f[@"code"] isEqual:@YES]) continue;
        NSString *exe = text(f, @"path").lastPathComponent;
        if (![exe.pathExtension.lowercaseString isEqual:@"exe"]) continue;
        if (!found || daisy_controls_start(exe, nil, nil, NULL)) found = exe;      // it can have a launcher beside it
    }
    [settingsOf(ident) setObject:found ?: @"" forKey:DaisyProgramKey];
    if (daisy_controls_start(found, nil, nil, NULL)) dispatch_async(dispatch_get_main_queue(), ^{ [NSNotificationCenter.defaultCenter postNotificationName:DaisyControlsChanged object:nil]; });
}
void daisy_library_learn(void) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        for (NSURL *u in [fm() contentsOfDirectoryAtURL:packages() includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:nil]) @autoreleasepool { learnProgram(u); }
    });
}
static NSString *const namesKey = @"DaisyNames";
static NSDictionary *nameOf(NSString *ident) {
    NSDictionary *n = ident ? [NSUserDefaults.standardUserDefaults dictionaryForKey:namesKey][ident] : nil;
    return [n isKindOfClass:NSDictionary.class] && text(n, @"name") && [n[@"at"] isKindOfClass:NSNumber.class] ? n : nil;
}
static NSString *ownName(NSString *ident) { NSString *n = text(nameOf(ident), @"name"); return n.length ? n : nil; }
static NSString *nameIn(NSDictionary *info) { return ownName(text(info, @"CFBundleIdentifier")) ?: text(info, @"CFBundleDisplayName") ?: text(info, @"CFBundleIdentifier"); }
static NSString *cleanName(NSString *name) {
    NSMutableCharacterSet *no = [NSCharacterSet.controlCharacterSet mutableCopy];
    [no formUnionWithCharacterSet:NSCharacterSet.newlineCharacterSet];
    NSString *n = [[[name componentsSeparatedByCharactersInSet:no] componentsJoinedByString:@" "] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    return n.length > 80 ? [n substringToIndex:[n rangeOfComposedCharacterSequenceAtIndex:80].location] : n;
}
static void keepName(NSString *ident, NSString *name, long long at) { @synchronized (namesKey) {
    NSMutableDictionary *all = [[NSUserDefaults.standardUserDefaults dictionaryForKey:namesKey] mutableCopy] ?: [NSMutableDictionary dictionary];
    all[ident] = @{@"name": name, @"at": @(at)};
    [NSUserDefaults.standardUserDefaults setObject:all forKey:namesKey];
} }
static DaisyControlGame *controlsOf(NSURL *folder) {
    NSDictionary *info = infoOf(folder);
    if (macPackage(info)) return nil;
    DaisyControlGame *c = [DaisyControlGame new];
    c.ident = text(info, @"CFBundleIdentifier");
    c.title = nameIn(info);
    if (!c.ident) return nil;
    NSUserDefaults *d = settingsOf(c.ident);
    NSString *why = nil, *start = daisy_controls_start(programOf(info), text(info, DaisyControlsStartKey), [d stringForKey:daisyOptionsKey] ?: [d stringForKey:daisyBuiltKey], &why);
    if ([daisy_controls() profile:start]) { c.start = start; c.why = why; }
    return c;
}
DaisyControlGame *daisy_game_controls(DaisyGame *g) { return g.folder ? controlsOf(g.folder) : nil; }
NSArray<DaisyControlGame *> *daisy_library_controls(void) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSURL *u in [fm() contentsOfDirectoryAtURL:packages() includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:nil]) {
        DaisyControlGame *c = controlsOf(u);
        if (c) [all addObject:c];
    }
    return [all sortedArrayUsingComparator:^NSComparisonResult(DaisyControlGame *a, DaisyControlGame *b) { return [a.title localizedStandardCompare:b.title]; }];
}
static NSURL *coverOf(NSString *ident) { return [under(@"Covers") URLByAppendingPathComponent:[ident stringByAppendingString:@".jpg"]]; }
static NSString *const playedKey = @"DaisyLastPlayed";

@implementation DaisyGame { NSUserDefaults *_settings; }
- (NSURL *)root { return rootOf(_ident); }
- (NSUserDefaults *)settings { return _settings = _settings ?: settingsOf(_ident); }
- (BOOL)sample { return !_folder; }
@end

/* A cover for a game without one: its name over a scene made of the name's own numbers, the same each time. */
UIImage *daisy_drawn_cover(NSString *name, BOOL lettered) {
    uint32_t n = 2166136261u;
    for (NSUInteger i = 0; i < name.length; i++) n = (n ^ [name characterAtIndex:i]) * 16777619u;
    n ^= n >> 15;
    CGFloat hue = (n % 360) / 360., W = 600, H = 900;
    UIColor *(^shade)(CGFloat, CGFloat, CGFloat) = ^(CGFloat turn, CGFloat s, CGFloat b) { return [UIColor colorWithHue:fmod(hue + turn + 1, 1) saturation:s brightness:b alpha:1]; };
    UIGraphicsImageRendererFormat *f = UIGraphicsImageRendererFormat.preferredFormat;
    f.scale = 1;
    f.opaque = YES;
    return [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(W, H) format:f] imageWithActions:^(UIGraphicsImageRendererContext *x) {
        CGContextRef c = x.CGContext;
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGGradientRef sky = CGGradientCreateWithColors(space, (__bridge CFArrayRef)@[(id)shade(.04, .70, .30).CGColor, (id)shade(-.04, .58, .68).CGColor], NULL);
        CGContextDrawLinearGradient(c, sky, CGPointZero, CGPointMake(0, 640), kCGGradientDrawsAfterEndLocation);
        CGGradientRelease(sky);
        CGColorSpaceRelease(space);
        CGFloat at = 170 + n / 7 % 260, r = 95 + n / 11 % 60;
        [shade(-.09, .30, 1) setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(at - r, 330 - r, 2 * r, 2 * r)] fill];
        for (int k = 0; k < 4; k++) {                       // hills, roofs or waves in front of the sun
            UIBezierPath *p = [UIBezierPath bezierPath];
            CGFloat y = 400 + k * 95, step = 40 + n / 13 % 50;
            [p moveToPoint:CGPointMake(0, H)];
            [p addLineToPoint:CGPointMake(0, y)];
            uint32_t m = n + (uint32_t)k * 7919;
            CGPoint last = CGPointMake(0, y);
            for (CGFloat px = 0; px <= W + step; px += step) {
                m = m * 1103515245u + 12345u;
                CGFloat up = (m >> 16) % 90;
                if (n % 3 == 0) { [p addLineToPoint:CGPointMake(px, y - up)]; [p addLineToPoint:CGPointMake(px + step, y - up)]; }
                else if (n % 3 == 1) [p addLineToPoint:CGPointMake(px + step / 2, y - up)];
                else {
                    CGPoint to = CGPointMake(px * 2, y - up);
                    [p addQuadCurveToPoint:CGPointMake((last.x + to.x) / 2, (last.y + to.y) / 2) controlPoint:last];
                    last = to;
                }
            }
            [p addLineToPoint:CGPointMake(W, H)];
            [p closePath];
            [shade(.02 * k, .66, .44 - k * .10) setFill];
            [p fill];
        }
        if (!lettered) return;
        NSMutableParagraphStyle *lines = [NSMutableParagraphStyle new];
        lines.lineHeightMultiple = .88;
        NSString *big = name.localizedUppercaseString;
        CGFloat size = 92;
        CGRect box = CGRectZero;
        NSDictionary *a = nil;
        for (; size > 30; size -= 4) {                      // no word is broken
            a = @{NSFontAttributeName: [UIFont systemFontOfSize:size weight:UIFontWeightBlack width:UIFontWidthExpanded], NSForegroundColorAttributeName: UIColor.whiteColor, NSParagraphStyleAttributeName: lines};
            CGFloat widest = 0;
            for (NSString *w in [big componentsSeparatedByString:@" "]) widest = MAX(widest, [w sizeWithAttributes:a].width);
            box = [big boundingRectWithSize:CGSizeMake(W - 80, H) options:NSStringDrawingUsesLineFragmentOrigin attributes:a context:nil];
            if (widest <= W - 80 && box.size.height < 330) break;
        }
        [big drawWithRect:CGRectMake(40, H - 48 - box.size.height, W - 80, box.size.height + 10) options:NSStringDrawingUsesLineFragmentOrigin attributes:a context:nil];
    }];
}
static void dress(DaisyGame *g) {
    UIImage *art = [UIImage imageWithContentsOfFile:coverOf(g.ident).path];
    g.ownCover = art != nil;
    for (NSString *kind in g.folder ? @[@"jpg", @"png", @"heic"] : @[])
        art = art ?: [UIImage imageWithContentsOfFile:[g.folder.path stringByAppendingPathComponent:[@"LauncherArt." stringByAppendingString:kind]]];
    g.cover = art ?: daisy_drawn_cover(g.name, YES);
    g.backdrop = art ?: daisy_drawn_cover(g.name, NO);
}
/* The later change of a cover wins, here or on the Mac, so each has its time. One from before this was kept has its file's. */
static NSString *const coversKey = @"DaisyCoversChanged";
static long long coverAt(NSString *ident) {
    NSNumber *kept = [NSUserDefaults.standardUserDefaults dictionaryForKey:coversKey][ident];
    if (kept) return kept.longLongValue;
    NSDate *d = [fm() attributesOfItemAtPath:coverOf(ident).path error:nil].fileModificationDate;
    return d ? (long long)(d.timeIntervalSince1970 * 1000) : 0;
}
static void keepCoverAt(NSString *ident, long long at) { @synchronized (coversKey) {
    NSMutableDictionary *all = [[NSUserDefaults.standardUserDefaults dictionaryForKey:coversKey] mutableCopy] ?: [NSMutableDictionary dictionary];
    all[ident] = @(at);
    [NSUserDefaults.standardUserDefaults setObject:all forKey:coversKey];
} }
NSDictionary<NSString *, NSNumber *> *daisy_covers(void) {
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    for (NSURL *u in [fm() contentsOfDirectoryAtURL:packages() includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:nil]) {
        NSString *ident = text(infoOf(u), @"CFBundleIdentifier");
        if (ident) all[ident] = @(coverAt(ident));
    }
    return all;
}
NSData *daisy_cover_data(NSString *ident) { return [NSData dataWithContentsOfURL:coverOf(ident)]; }
BOOL daisy_cover_take(NSString *ident, NSData *data, long long at) {
    if (!daisy_covers()[ident] || llabs(at) <= llabs(coverAt(ident)) || (at > 0) != (data.length > 0) || (data && ![UIImage imageWithData:data])) return NO;
    if (!data) [fm() removeItemAtURL:coverOf(ident) error:nil];
    else if (![data writeToURL:coverOf(ident) atomically:YES]) return NO;
    keepCoverAt(ident, at);
    return YES;
}
NSDictionary<NSString *, NSDictionary *> *daisy_names(void) {
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    for (NSURL *u in [fm() contentsOfDirectoryAtURL:packages() includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:nil]) {
        NSString *ident = text(infoOf(u), @"CFBundleIdentifier");
        NSDictionary *n = nameOf(ident);
        if (n) all[ident] = n;
    }
    return all;
}
static void renamed(NSString *ident) {                      // what the game's own settings call it, if it runs
    if (![ident isEqual:running]) return;
    NSString *n = ownName(ident);
    dispatch_async(dispatch_get_main_queue(), ^{ daisy_launch_name = n; });
}
BOOL daisy_name_take(NSString *ident, NSString *name, long long at) {
    if (at <= [nameOf(ident)[@"at"] longLongValue] || !daisy_covers()[ident]) return NO;
    keepName(ident, cleanName(name), at);
    renamed(ident);
    return YES;
}
void daisy_game_rename(DaisyGame *g, NSString *name) {
    if (g.sample) return;
    NSString *own = text(infoOf(g.folder), @"CFBundleDisplayName") ?: g.ident, *n = cleanName(name);
    if ([n isEqual:own]) n = @"";
    if (![n isEqual:ownName(g.ident) ?: @""])
        keepName(g.ident, n, MAX((long long)(NSDate.date.timeIntervalSince1970 * 1000), [nameOf(g.ident)[@"at"] longLongValue] + 1));    // also after one from a clock that is ahead
    renamed(g.ident);
    g.name = n.length ? n : own;
    g.ownName = n.length > 0;
    dress(g);
}
BOOL daisy_game_set_cover(DaisyGame *g, UIImage *cover) {
    BOOL ok = YES;
    if (cover) {
        CGFloat by = MIN(1, 1200 / MAX(cover.size.width, cover.size.height));
        CGSize size = CGSizeMake(MAX(1, round(cover.size.width * by)), MAX(1, round(cover.size.height * by)));
        UIGraphicsImageRendererFormat *f = UIGraphicsImageRendererFormat.preferredFormat;
        f.scale = 1;
        UIImage *small = [[[UIGraphicsImageRenderer alloc] initWithSize:size format:f] imageWithActions:^(UIGraphicsImageRendererContext *x) { (void)x; [cover drawInRect:(CGRect){CGPointZero, size}]; }];
        ok = [UIImageJPEGRepresentation(small, .9) writeToURL:coverOf(g.ident) atomically:YES];
    }
    if (ok && !g.sample) {
        long long before = llabs(coverAt(g.ident)), now = MAX((long long)(NSDate.date.timeIntervalSince1970 * 1000), before + 1);     // also after one from a clock that is ahead
        if (!cover) [fm() removeItemAtURL:coverOf(g.ident) error:nil];
        keepCoverAt(g.ident, cover ? now : -now);
    }
    dress(g);
    return ok;
}

NSArray<DaisyGame *> *daisy_games(BOOL samples) {
    NSMutableArray *all = [NSMutableArray array];
    NSDictionary *played = [NSUserDefaults.standardUserDefaults dictionaryForKey:playedKey];
    for (NSURL *u in [fm() contentsOfDirectoryAtURL:packages() includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:nil]) {
        NSDictionary *info = infoOf(u);
        if (!text(info, @"CFBundleIdentifier")) continue;
        DaisyGame *g = [DaisyGame new];
        g.folder = u;
        g.ident = info[@"CFBundleIdentifier"];
        g.name = nameIn(info);
        g.ownName = ownName(g.ident) != nil;
        g.problem = mismatch(info);
        g.macGame = macPackage(info);
        g.ready = isSigned(u);
        g.external = [fm() fileExistsAtPath:[u URLByAppendingPathComponent:@"GameFiles.plist"].path] && ![fm() fileExistsAtPath:[u URLByAppendingPathComponent:@"data"].path];
        g.state = g.problem ? GameNeedsUpdate : g.external && ![fm() fileExistsAtPath:[g.root URLByAppendingPathComponent:@"data"].path] ? GameNeedsFiles : GameReady;
        g.played = played[g.ident];
        dress(g);
        [all addObject:g];
    }
    /* Made-up games that show every state a game can be in. They do not run. */
    NSArray *made = @[@[@"Night Harbor", @(GameReady), @""], @[@"Copper Skies", @(GameDriveAway), @"Game Drive"], @[@"Hollow Signal", @(GameNeedsFiles), @""], @[@"Green Acres", @(GameNeedsUpdate), @""]];
    for (NSArray *m in samples ? made : @[]) {
        DaisyGame *g = [DaisyGame new];
        g.name = m[0];
        g.ident = [@"sample." stringByAppendingString:[m[0] stringByReplacingOccurrencesOfString:@" " withString:@"-"]];
        g.state = [m[1] intValue];
        g.external = YES;
        g.ready = YES;
        g.zip = g.state == GameNeedsFiles ? nil : [m[0] stringByAppendingString:@".zip"];
        g.place = [m[2] length] ? m[2] : nil;
        g.problem = g.state == GameNeedsUpdate ? @"It was made for another version of Transplant." : nil;
        dress(g);
        [all addObject:g];
    }
    return [all sortedArrayUsingComparator:^NSComparisonResult(DaisyGame *a, DaisyGame *b) {
        if (a.sample != b.sample) return a.sample ? NSOrderedDescending : NSOrderedAscending;
        if (a.played || b.played) return [b.played ?: NSDate.distantPast compare:a.played ?: NSDate.distantPast];
        return [a.name localizedStandardCompare:b.name];
    }];
}
DaisyGameState daisy_game_state(DaisyGame *g) {
    if (g.sample || g.problem || !g.external) return g.state;
    DaisyGameSource *source = [[DaisyGameSource alloc] initWithRoot:g.root];
    if (![fm() contentsOfDirectoryAtPath:[g.root.path stringByAppendingPathComponent:@"data"] error:nil].count) return GameNeedsFiles;
    DaisyGameFiles *files = [[DaisyGameFiles alloc] initWithManifest:[g.folder URLByAppendingPathComponent:@"GameFiles.plist"] root:g.root];
    if (![files usesZip]) return GameReady;
    g.zip = source.name;
    g.place = source.place;
    g.moved = source.moved && !source.saved[@"local"];
    return [source open] ? GameReady : GameDriveAway;
}
unsigned long long daisy_game_size(NSURL *folder) {
    unsigned long long total = 0;
    for (NSURL *u in folder ? [fm() enumeratorAtURL:folder includingPropertiesForKeys:@[NSURLTotalFileAllocatedSizeKey] options:0 errorHandler:nil] : nil) @autoreleasepool {
        NSNumber *n = nil;
        if ([u getResourceValue:&n forKey:NSURLTotalFileAllocatedSizeKey error:nil]) total += n.unsignedLongLongValue;
    }
    return total;
}
unsigned long long daisy_game_uses(DaisyGame *g, unsigned long long *away, NSString **drive) {
    DaisyGameSource *zip = [[DaisyGameSource alloc] initWithRoot:g.root];
    unsigned long long size = zip.name ? zip.size : 0;
    if (away) *away = zip.place ? size : 0;
    if (drive) *drive = zip.place;
    return daisy_game_size(g.folder) + daisy_game_size(g.root) + (zip.place ? 0 : size);
}
NSArray<NSURL *> *daisy_zips_of(unsigned long long size) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSURL *u in [fm() contentsOfDirectoryAtURL:[fm() URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject includingPropertiesForKeys:@[NSURLFileSizeKey] options:0 error:nil]) {
        NSNumber *n = nil;
        [u getResourceValue:&n forKey:NSURLFileSizeKey error:nil];
        if ([u.pathExtension.lowercaseString isEqual:@"zip"] && (!size || n.unsignedLongLongValue == size)) [all addObject:u];
    }
    return all;
}
static void tidy(DaisyGame *g);
void daisy_game_remove(DaisyGame *g) { tidy(g); if (g.folder) [fm() removeItemAtURL:g.folder error:nil]; }

/* Unpacks a package beside the others and puts it in place once it is whole. An earlier version of the game goes; its files
 * and saves are elsewhere (daisy_library_root) and stay. */
BOOL daisy_game_add(NSURL *package, NSString **added, NSError **error) {
    NSString *name = nil;
    int fd = open(package.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (fd < 0) { *error = fail(@"%@ could not be opened: %s", package.lastPathComponent, strerror(errno)); return NO; }
    NSURL *fresh = [packages() URLByAppendingPathComponent:[@".new-" stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
    BOOL ok = [fm() createDirectoryAtURL:fresh withIntermediateDirectories:YES attributes:nil error:error] && daisy_unpack_game(fd, fresh, error);
    close(fd);
    if (ok) {
        NSDictionary *info = infoOf(fresh);
        NSString *ident = text(info, @"CFBundleIdentifier"), *why = mismatch(info);
        name = nameIn(info);
        if (!ident || !info[@"TransplantABI"] || [ident rangeOfString:@"^[A-Za-z0-9][A-Za-z0-9.-]{0,99}$" options:NSRegularExpressionSearch].location == NSNotFound ||
            ![fm() fileExistsAtPath:libraryOf(fresh).path] || (macPackage(info) && !macComplete(fresh, info)) ||
            (imagesApart(info) && ![fm() fileExistsAtPath:imagesOf(fresh).path])) *error = fail(@"%@ is not a Transplant game package.", package.lastPathComponent);
        else if (why) *error = fail(@"%@ can not be added. %@", name, why);
        else {
            if (!daisy_sign_team() || daisy_sign_name()) ok = signAll(fresh, ident, error);
            NSURL *place = [packages() URLByAppendingPathComponent:[ident stringByAppendingString:@".game"] isDirectory:YES];
            NSURL *old = [packages() URLByAppendingPathComponent:[@".old-" stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
            if (ok) {
                if (macPackage(info) && macPackage(infoOf(place))) daisy_mac_collect(place, rootOf(ident), fresh);      // its saves may lie in there
                BOOL had = [fm() moveItemAtURL:place toURL:old error:nil];
                ok = [fm() moveItemAtURL:fresh toURL:place error:error];
                if (!ok && had) [fm() moveItemAtURL:old toURL:place error:nil];
                [fm() removeItemAtURL:old error:nil];
                [place setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
            }
            if (ok && macPackage(info)) daisy_mac_came(place);
            if (ok) {                                               // this build may have others
                [settingsOf(ident) removeObjectForKey:daisyBuiltKey];
                [settingsOf(ident) removeObjectForKey:DaisyProgramKey];
                learnProgram(place);
            }
            if (ok) { *added = ident; fprintf(stderr, "Transplant library: added %s (%s)\n", ident.UTF8String, name.UTF8String); return YES; }
        }
    }
    [fm() removeItemAtURL:fresh error:nil];
    fprintf(stderr, "Transplant library: %s was not added: %s\n", package.lastPathComponent.UTF8String, (*error).localizedDescription.UTF8String);
    return NO;
}

static BOOL apart(DaisyGame *g, BOOL (^work)(void), NSError **error);
static NSString *const sentKey = @"DaisySentZip";            // {name, sum} of the zip that came from a Mac
NSDictionary *daisy_library_stock(void) {
    NSMutableDictionary *games = [NSMutableDictionary dictionary];
    NSMutableArray *zips = [NSMutableArray array];
    for (DaisyGame *g in daisy_games(NO)) {
        DaisyGameSource *zip = [[DaisyGameSource alloc] initWithRoot:g.root];
        games[g.ident] = @{@"package": @(daisy_game_size(g.folder)), @"data": @(daisy_game_size(g.root)), @"zip": @(zip.name && !zip.place ? zip.size : 0),
                           @"sum": [g.settings dictionaryForKey:sentKey][@"sum"] ?: @""};
    }
    for (NSURL *u in daisy_zips_of(0)) { NSNumber *n = nil; [u getResourceValue:&n forKey:NSURLFileSizeKey error:nil]; if (n) [zips addObject:n]; }
    return @{@"games": games, @"zips": zips};
}
BOOL daisy_game_has(DaisyGame *g, NSString *sum) { return [[g.settings dictionaryForKey:sentKey][@"sum"] isEqual:sum] && daisy_game_state(g) == GameReady; }
BOOL daisy_game_give(DaisyGame *g, NSURL *sent, NSString *name, NSString *sum, void (^news)(unsigned long long, unsigned long long), NSError **error) {
    NSURL *docs = [fm() URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject, *zip = [docs URLByAppendingPathComponent:name], *was = sent;
    BOOL there = [sent.URLByDeletingLastPathComponent.path isEqual:docs.path];     // it lies in Documents already
    if (there) zip = sent;
    for (int i = 2; !there && [fm() fileExistsAtPath:zip.path]; i++)
        zip = [docs URLByAppendingPathComponent:[NSString stringWithFormat:@"%@ %d.zip", name.stringByDeletingPathExtension, i]];
    [fm() createDirectoryAtURL:g.root withIntermediateDirectories:YES attributes:nil error:nil];
    DaisyGameFiles *files = [[DaisyGameFiles alloc] initWithManifest:[g.folder URLByAppendingPathComponent:@"GameFiles.plist"] root:g.root];
    if (!files) { *error = fail(@"%@ has its files inside already.", g.name); return NO; }
    if (!there && ![fm() moveItemAtURL:sent toURL:zip error:error]) return NO;
    DaisyGameSource *source = [[DaisyGameSource alloc] initWithRoot:g.root];
    files.streaming = YES;
    BOOL ok = [files importFrom:zip progress:^BOOL(NSString *step, unsigned long long done, unsigned long long total) { (void)step; if (news) news(done, total); return YES; } error:error];
    BOOL plays = ok && [files usesZip];                     // else all of it was unpacked and the zip is not needed
    if (plays) ok = [source remember:zip error:error]; else if (ok) [source forget];
    [files unmount];
    [g.settings setBool:plays forKey:@"DaisyPlayFromZip"];
    NSString *old = [g.settings dictionaryForKey:sentKey][@"name"];
    if (!ok && !there) [fm() moveItemAtURL:zip toURL:was error:nil];      // many GB that came over the air: another try does not need them again
    else if (ok && !plays && !there) [fm() removeItemAtURL:zip error:nil];
    if (ok) {
        /* The one that an earlier send left here is no longer used. One that the player put there stays. */
        if (old.length && ![old isEqual:zip.lastPathComponent]) [fm() removeItemAtURL:[docs URLByAppendingPathComponent:old.lastPathComponent] error:nil];
        [g.settings setObject:@{@"name": plays ? zip.lastPathComponent : @"", @"sum": sum} forKey:sentKey];
    }
    fprintf(stderr, "Transplant library: files for %s: %s\n", g.ident.UTF8String, ok ? plays ? "played from the zip" : "unpacked" : (*error).localizedDescription.UTF8String);
    return ok;
}

BOOL daisy_files_busy(void) { return running && !ended && daisy_plays_from_zip(); }
static DaisyGameFiles *filesOf(DaisyGame *g) { return [[DaisyGameFiles alloc] initWithManifest:[g.folder URLByAppendingPathComponent:@"GameFiles.plist"] root:g.root]; }
BOOL daisy_game_import(DaisyGame *g, NSURL *from, BOOL streaming, BOOL *unpacked, DaisyProgress progress, NSError **error) {
    if (daisy_files_busy()) { *error = fail(@"The game that is waiting reads its files from a zip. Close it first."); return NO; }
    BOOL folder = NO;
    [fm() fileExistsAtPath:from.path isDirectory:&folder];
    [fm() createDirectoryAtURL:g.root withIntermediateDirectories:YES attributes:nil error:nil];
    DaisyGameFiles *files = filesOf(g);
    if (!files) { *error = fail(@"%@ has its files inside already.", g.name); return NO; }
    DaisyGameSource *source = [[DaisyGameSource alloc] initWithRoot:g.root];
    BOOL stream = files.streaming = streaming && !folder, ok = [files importFrom:from progress:progress error:error], plays = ok && stream && [files usesZip];
    if (plays) plays = ok = [source remember:from error:error];
    else if (ok) [source forget];
    [files unmount];
    if (ok) [g.settings setBool:plays forKey:@"DaisyPlayFromZip"];
    *unpacked = ok && stream && !plays;
    fprintf(stderr, "Transplant library: files for %s: %s\n", g.ident.UTF8String, ok ? plays ? "played from the zip" : "unpacked" : (*error).localizedDescription.UTF8String);
    return ok;
}
static NSURL *listOf(DaisyGame *g) { return [g.folder URLByAppendingPathComponent:@"GameFiles.plist"]; }
static BOOL isOpen(DaisyGame *g) { return daisy_files_busy() || ([running isEqual:g.ident] && !ended); }
void daisy_game_settle(DaisyGame *g) { if (g.external && !g.sample && !isOpen(g)) daisy_files_settle(g.root, listOf(g)); }
unsigned long long daisy_game_movable(DaisyGame *g) { return g.external && !g.sample ? daisy_files_movable(g.root, listOf(g)) : 0; }
/* Another game that reads from the same zip. */
static BOOL sharesZip(DaisyGame *g) {
    NSString *mine = [[[[DaisyGameSource alloc] initWithRoot:g.root] open].URLByResolvingSymlinksInPath path];
    for (DaisyGame *o in mine ? daisy_games(NO) : @[])
        if (![o.ident isEqual:g.ident] && [[[[[DaisyGameSource alloc] initWithRoot:o.root] open].URLByResolvingSymlinksInPath path] isEqual:mine]) return YES;
    return NO;
}
BOOL daisy_game_move(DaisyGame *g, NSURL *folder, NSString **stayed, DaisyProgress progress, NSError **error) {
    if (isOpen(g)) { *error = fail(@"Close %@ first. A game's files cannot move while it is open.", daisy_running() && ![daisy_running() isEqual:g.ident] ? @"the game that is waiting" : g.name); return NO; }
    return apart(g, ^BOOL {
        BOOL ok = daisy_files_move(g.root, listOf(g), g.name, folder, sharesZip(g), stayed, progress, error);
        if (ok) {
            [g.settings setBool:YES forKey:@"DaisyPlayFromZip"];
            NSDictionary *sent = [g.settings dictionaryForKey:sentKey];       // its name is of a file in Documents
            if (sent) [g.settings setObject:@{@"name": folder ? @"" : [[DaisyGameSource alloc] initWithRoot:g.root].name ?: @"", @"sum": sent[@"sum"] ?: @""} forKey:sentKey];
        }
        fprintf(stderr, "Transplant library: files for %s: %s\n", g.ident.UTF8String, ok ? folder ? "moved to another folder" : "moved back" : (*error).localizedDescription.UTF8String);
        return ok;
    }, error);
}
BOOL daisy_game_ready(DaisyGame *g, DaisyProgress progress, NSError **error) {
    daisy_play_from(nil, nil);
    if (!g.external) return YES;
    daisy_game_settle(g);
    DaisyGameFiles *files = filesOf(g);
    DaisyGameSource *source = [[DaisyGameSource alloc] initWithRoot:g.root];
    if (!files) { *error = fail(@"The list of this game's files cannot be read. Add the game again."); return NO; }
    BOOL zipped = files.streaming = [files usesZip];
    NSURL *zip = zipped ? [source open] : nil;
    if (zipped && !zip) {
        *error = source.place ? fail(@"Connect %@ to play. The game is in %@ on that drive.", source.place, source.name) : fail(@"%@ is no longer where it was. Put it back, or choose where it is now.", source.name ?: @"The game zip");
        return NO;
    }
    if (zipped && ![files mount:zip error:error]) return NO;
    NSArray *missing = [files missing:progress error:error];
    if (missing.count) *error = fail(@"%lu of %lu game files are missing or changed in this version. Choose the zip that has them.", (unsigned long)missing.count, (unsigned long)files.fileCount);
    if (!missing || missing.count) { [files unmount]; return NO; }
    [g.settings setBool:zipped forKey:@"DaisyPlayFromZip"];
    daisy_play_from(files, source);
    return YES;
}

// ---------------------------------------------------------------- saves

@implementation DaisyBackup @end
NSURL *daisy_backups_folder(void) { return [[fm() URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"Saves" isDirectory:YES]; }
DaisyBackup *daisy_backup_of(NSURL *zip) {
    NSDictionary *info = daisy_save_info(zip);
    if (!info) return nil;
    DaisyBackup *b = [DaisyBackup new];
    b.file = zip;
    b.ident = info[@"game"]; b.title = info[@"title"]; b.device = info[@"device"];
    b.why = [info[@"why"] isKindOfClass:NSString.class] ? info[@"why"] : nil;
    b.made = [NSDate dateWithTimeIntervalSince1970:[info[@"made"] doubleValue]];
    b.size = [[fm() attributesOfItemAtPath:zip.path error:nil] fileSize];
    return b;
}
NSArray<DaisyBackup *> *daisy_backups(NSString *ident) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSURL *u in [fm() contentsOfDirectoryAtURL:daisy_backups_folder() includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:nil]) {
        DaisyBackup *b = [u.pathExtension.lowercaseString isEqual:@"zip"] ? daisy_backup_of(u) : nil;
        if ([b.ident isEqual:ident]) [all addObject:b];
    }
    return [all sortedArrayUsingComparator:^NSComparisonResult(DaisyBackup *a, DaisyBackup *b) { return [b.made compare:a.made]; }];
}
/* Before anything looks at a Mac game's saves: what it wrote into its own folder joins them. Once after each run is enough. */
static void tidy(DaisyGame *g) {
    static NSMutableSet *done;
    if (!g.macGame || !g.folder || getenv("PE2_PACKAGES")) return;
    @synchronized (DaisyGame.class) {
        if (!done) done = [NSMutableSet set];
        if ([running isEqual:g.ident]) { if (!ended) return; [done removeObject:g.ident]; }
        if ([done containsObject:g.ident]) return;
        [done addObject:g.ident];
        daisy_mac_collect(g.folder, g.root, nil);
    }
}
static DaisySaves *savesOf(DaisyGame *g, NSError **error) {
    if ([running isEqual:g.ident] && !ended) { *error = fail(@"Close %@ first. It can write its saves while it is open.", g.name); return nil; }
    tidy(g);
    DaisySaves *s = [[DaisySaves alloc] initWithRoot:g.root manifest:g.external ? [g.folder URLByAppendingPathComponent:@"GameFiles.plist"] : nil game:g.ident title:g.name];
    s.macGame = g.macGame;
    return s;
}
static NSURL *keep(DaisySaves *saves, NSString *why, DaisyProgress progress, NSError **error) {
    NSURL *folder = daisy_backups_folder();
    for (NSString *n in [fm() contentsOfDirectoryAtPath:folder.path error:nil]) if ([n hasPrefix:@".new-"]) [fm() removeItemAtURL:[folder URLByAppendingPathComponent:n] error:nil];     // of one that was cut off
    return [saves backUpInto:folder device:TARGET_OS_MACCATALYST ? @"Mac" : UIDevice.currentDevice.model why:why progress:progress error:error];
}
NSURL *daisy_saves_keep(DaisyGame *g, DaisyProgress progress, NSError **error) {
    DaisySaves *saves = savesOf(g, error);
    return saves ? keep(saves, nil, progress, error) : nil;
}
/* What is there now, first. YES too if there is nothing. */
static BOOL keepFirst(DaisyGame *g, DaisySaves *saves, NSString *why, NSURL *except, DaisyProgress progress, NSError **error) {
    if (![saves files].count) return YES;
    if (!keep(saves, why, progress, error)) return NO;
    int kept = 0;
    for (DaisyBackup *b in daisy_backups(g.ident)) if (b.why && ![b.why isEqual:daisyNotChosen] && ![b.why isEqual:daisyBeforeSync] && ++kept > 3 && ![b.file.URLByResolvingSymlinksInPath.path isEqual:except.URLByResolvingSymlinksInPath.path]) [fm() removeItemAtURL:b.file error:nil];
    return YES;
}
/* Runs what changes the saves by the person's own wish, with syncing out of the way (ios/SyncLink.h). */
static BOOL apart(DaisyGame *g, BOOL (^work)(void), NSError **error) {
    for (int i = 0; ![DaisySync.shared hold:g.ident]; i++) {
        if (i == 100) { *error = fail(@"Saves from another device are being put in place. Try again in a moment."); return NO; }
        usleep(100000);
    }
    BOOL ok = work();
    [DaisySync.shared free:g.ident];
    return ok;
}
static BOOL deleteSaves(DaisyGame *g, NSUInteger *left, DaisyProgress progress, NSError **error);
static BOOL restoreSaves(DaisyGame *g, NSURL *zip, DaisyProgress progress, NSError **error);
BOOL daisy_saves_restore(DaisyGame *g, NSURL *zip, DaisyProgress progress, NSError **error) { return apart(g, ^{ return restoreSaves(g, zip, progress, error); }, error); }
BOOL daisy_saves_delete(DaisyGame *g, NSUInteger *left, DaisyProgress progress, NSError **error) {
    return apart(g, ^{ BOOL ok = deleteSaves(g, left, progress, error); if (ok) [DaisySync.shared cleared:g.ident]; return ok; }, error);
}
static BOOL restoreSaves(DaisyGame *g, NSURL *zip, DaisyProgress progress, NSError **error) {
    DaisySaves *saves = savesOf(g, error);
    DaisyBackup *b = daisy_backup_of(zip);
    if (saves && b && ![b.ident isEqual:g.ident]) { *error = fail(@"This is a backup of %@, not of %@.", b.title, g.name); return NO; }
    if (saves && g.external && ![fm() fileExistsAtPath:[g.root URLByAppendingPathComponent:@".daisy-import.plist"].path]) { *error = fail(@"Add the game files of %@ first, then restore.", g.name); return NO; }
    return saves && keepFirst(g, saves, @"Before restoring", zip, progress, error) && [saves restore:zip error:error];
}
static BOOL deleteSaves(DaisyGame *g, NSUInteger *left, DaisyProgress progress, NSError **error) {
    DaisySaves *saves = savesOf(g, error);
    if (!saves) return NO;
    if (![saves files].count) { *error = fail(@"%@ has not saved anything yet.", g.name); return NO; }
    /* Files that came with the game and that it changed are fetched from its zip again. Without the zip they stay as they are. */
    DaisyGameSource *source = g.external && !daisy_files_busy() ? [[DaisyGameSource alloc] initWithRoot:g.root] : nil;
    NSURL *zip = source.name ? [source open] : nil;
    if (!keepFirst(g, saves, @"Before deleting", nil, progress, error) || ![saves removeWithOriginals:zip != nil error:error]) return NO;
    *left = zip ? 0 : [saves files].count;
    if (!zip) return YES;
    DaisyGameFiles *files = filesOf(g);
    files.streaming = YES;
    BOOL ok = [files importFrom:zip progress:progress error:error];
    [files unmount];
    return ok;
}

/* What ios/SyncLink.h keeps the same on other devices. A game whose files are not here yet keeps saves to pass on, and to use later. */
NSArray<DaisySyncGame *> *daisy_sync_games(void) {
    NSMutableArray *all = [NSMutableArray array];
    for (DaisyGame *g in daisy_games(NO)) {
        DaisySyncGame *s = [DaisySyncGame new];
        s.ident = g.ident;
        s.title = text(infoOf(g.folder), @"CFBundleDisplayName") ?: g.ident;
        s.busy = [running isEqual:g.ident] && !ended;
        tidy(g);
        if (!g.external || [fm() fileExistsAtPath:[g.root URLByAppendingPathComponent:@".daisy-import.plist"].path]) {
            s.root = g.root;
            s.macGame = g.macGame;
            s.manifest = g.external ? [g.folder URLByAppendingPathComponent:@"GameFiles.plist"] : nil;
        }
        [all addObject:s];
    }
    return all;
}
NSDictionary<NSString *, NSDictionary *> *daisy_options_all(void) {
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    for (NSURL *u in [fm() contentsOfDirectoryAtURL:packages() includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:nil]) {
        NSString *ident = text(infoOf(u), @"CFBundleIdentifier");
        NSUserDefaults *d = ident ? settingsOf(ident) : nil;
        long long at = [[d objectForKey:daisyOptionsAtKey] longLongValue];
        if (at <= 0) continue;
        NSString *built = [d stringForKey:daisyBuiltKey], *line = [d stringForKey:daisyOptionsKey] ?: built ? daisy_options_line(daisy_split_built(built)) : nil;
        all[ident] = line ? @{@"at": @(at), @"line": line} : @{@"at": @(at)};
    }
    return all;
}
void daisy_options_take(NSString *ident, NSString *line, long long at) {
    NSUserDefaults *d = settingsOf(ident);
    NSString *built = [d stringForKey:daisyBuiltKey];
    daisy_keep_options_in(d, built ? daisy_split_built(built) : nil, line);
    [d setObject:@(at) forKey:daisyOptionsAtKey];
    fprintf(stderr, "Transplant library: launch options for %s from another device\n", ident.UTF8String);
}
/* What another device needs to play it: the package, and the zip with the game's files. */
NSArray<DaisyParcel *> *daisy_game_parcels(DaisyGame *g, NSString **lacks) {
    tidy(g);
    unsigned long long size = daisy_game_size(g.folder);
    NSURL *folder = g.folder;
    DaisyParcel *game = [DaisyParcel new];
    game.kind = @"game"; game.game = g.ident; game.room = size * 2;
    game.abi = text(infoOf(folder), @"TransplantABI");
    NSURL *zip = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:[[text(infoOf(folder), @"CFBundleDisplayName") ?: g.ident stringByReplacingOccurrencesOfString:@"/" withString:@"-"] stringByAppendingString:@".transplant"]];
    game.file = ^NSURL *(void (^news)(unsigned long long, unsigned long long), NSError **error) {
        return daisy_zip_folder(folder, zip, [NSSet setWithObjects:@"TransplantSent.txt", DaisyMacList, nil], ^BOOL(unsigned long long done) { news(done, size); return YES; }, error) ? zip : nil;
    };
    game.over = ^{ [fm() removeItemAtURL:zip error:nil]; };
    if (!g.external) return @[game];
    DaisyGameSource *source = [[DaisyGameSource alloc] initWithRoot:g.root];
    if (!source.name) { *lacks = @"Its files are unpacked on this device, so only the game itself goes. Add the game files there from a zip, or from your Mac."; return @[game]; }
    if (![source open]) { *lacks = source.place ? [NSString stringWithFormat:@"Its files are on %@, which is not connected, so only the game itself goes.", source.place] : @"Its zip is no longer where it was, so only the game itself goes."; return @[game]; }
    DaisyParcel *files = [DaisyParcel new];
    files.kind = @"files"; files.game = g.ident; files.room = source.size + daisy_game_size(g.root);
    files.file = ^NSURL *(void (^news)(unsigned long long, unsigned long long), NSError **error) {
        (void)news;
        NSURL *u = [source open];
        if (!u) *error = fail(@"The zip with its files is not there.");
        return u;
    };
    return @[game, files];
}

static BOOL chosen(DaisyGame *game, double start) {
    learnProgram(game.folder);
    chosenGame = [NSBundle bundleWithURL:game.folder];
    chosenSettings = settingsOf(game.ident);
    [chosenSettings setObject:@(daisy_built_options() ?: "") ?: @"" forKey:daisyBuiltKey];
    if (!daisy_wide && ![chosenSettings stringForKey:DaisyProgramKey].length) [chosenSettings setObject:@(*daisy_program_exe_at ?: "") forKey:DaisyProgramKey];     // no list of files said it
    fprintf(stderr, "Transplant library: %s loaded in %.2f s, %s-bit\n", game.ident.UTF8String, NSProcessInfo.processInfo.systemUptime - start, daisy_wide ? "64" : "32");
    return YES;
}
/* A Mac game: game.dylib is its Mac library (macios/kit), which loads the game's own program and starts it. It looks symbols
 * up with the system's own dlsym, because it has one of its own for the game. Everything stays loaded, as with Windows games. */
const TransplantControls *daisy_mac;
static id<CAMetalDrawable> macDrawable(CAMetalLayer *layer) {
    daisy_show(nil, nil);                           // the game shows its pictures itself, at the rate that this waits for
    daisy_frame_shown();
    return daisy_next_drawable(layer);
}
static void macPad(void) { dispatch_async(dispatch_get_main_queue(), ^{ [NSNotificationCenter.defaultCenter postNotificationName:@"DaisyTouchReady" object:nil]; }); }
static const TransplantApp macApp = {sizeof macApp, macDrawable, daisy_gpu_ran, macPad};
static int (*macStart)(UIView *, NSBundle *, NSURL *, NSArray<NSString *> *, void *(*)(void *, const char *));
BOOL daisy_mac_game(void) { return macStart != NULL; }
int daisy_mac_start(UIView *view) {
    NSString *own = [chosenSettings stringForKey:daisyOptionsKey];
    if (own.length > daisyOptionsLongest) own = [own substringToIndex:daisyOptionsLongest];
    return macStart(view, chosenGame, daisy_library_root(), own ? daisy_split_options(own) : nil, dlsym);
}

/* Signs the game if it has to be, loads its code and points the runtime at it. Not on the main queue: signing takes time. */
BOOL daisy_game_load(DaisyGame *game, NSError **error) {
    if (game.problem) { *error = fail(@"%@", game.problem); return NO; }
    NSURL *lib = libraryOf(game.folder);
    if (!signAll(game.folder, game.ident, error)) return NO;
    double start = NSProcessInfo.processInfo.systemUptime;
    room(lib);
    void *image = dlopen(lib.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    NSString *why = image ? nil : @(dlerror() ?: "no reason given");
    if (!image && daisy_engine64.logFree) daisy_engine64.logFree();
    room(nil);
    if (!image) {
        fprintf(stderr, "Transplant library: %s did not load: %s\n", game.ident.UTF8String, why.UTF8String);
        /* dlopen names every path it tried. The log has them all, the message only what was wrong with the file. */
        NSString *path = lib.path.stringByResolvingSymlinksInPath, *brief = why;
        for (NSString *part in [why componentsSeparatedByString:@"), '"]) {
            NSRange at = [part rangeOfString:@"' ("];
            if (at.location != NSNotFound && ![part containsString:@"(no such file"]) { brief = [part substringFromIndex:NSMaxRange(at)]; break; }
        }
        for (NSString *long_ in @[path, lib.path]) brief = [brief stringByReplacingOccurrencesOfString:long_ withString:@"game.dylib"];
        *error = fail(@"iOS did not load %@.\n\n%@", game.name, brief);
        return NO;
    }
    if (game.macGame) {
        void *start_ = dlsym(image, "transplant_mac_start");
        const TransplantControls *(*controls)(const TransplantApp *) = dlsym(image, "transplant_mac_controls");
        const TransplantControls *c = start_ && controls ? controls(&macApp) : NULL;
        if (!c || c->size < sizeof *c) { *error = fail(@"%@ has an incomplete Mac package.", game.name); return NO; }
        // The addresses that were held for a Windows game are free now
        uint64_t window[2] = {0, 0};
        if (daisy_engine64.letGo) daisy_engine64.letGo(window);
        if (window[1] > window[0]) vm_deallocate(mach_task_self(), (vm_address_t)window[0], (vm_size_t)(window[1] - window[0]));
        if (![fm() createDirectoryAtURL:game.root withIntermediateDirectories:YES attributes:nil error:error]) return NO;
        if (!getenv("PE2_PACKAGES")) {
            daisy_mac_collect(game.folder, game.root, nil);         // of a run that iOS cut off
            daisy_mac_place(game.folder, game.root);
        }
        chosenGame = [NSBundle bundleWithURL:game.folder];
        chosenSettings = settingsOf(game.ident);
        NSArray *built = [chosenGame objectForInfoDictionaryKey:@"DAISYArguments"];
        [chosenSettings setObject:[built isKindOfClass:NSArray.class] ? [built componentsJoinedByString:@","] : @"" forKey:daisyBuiltKey];
        macStart = start_;
        daisy_mac = c;
        fprintf(stderr, "Transplant library: %s loaded in %.2f s, Mac arm64\n", game.ident.UTF8String, NSProcessInfo.processInfo.systemUptime - start);
        return YES;
    }
    daisy_engine engine = {a64_leave, a64_safepoint, a64_spin, a64_unimpl, a64_trap, a64_cpuid, a64_rdtsc};
    daisy_game_entry_fn entry = (daisy_game_entry_fn)dlsym(image, DAISY_GAME_ENTRY);
    daisy_game64_entry_fn entry64 = (daisy_game64_entry_fn)dlsym(image, DAISY_GAME64_ENTRY);
    const daisy_game64 *w = entry64 ? entry64(&daisy_engine64.calls, sizeof engine) : NULL;
    if (w && w->magic == DAISY_GAME64_MAGIC && (w->size == sizeof *w || w->size == sizeof(daisy_variant64)) && fits(w->abi)) {
        if (!daisy_engine64.images(imagesApart(infoOf(game.folder)) ? imagesOf(game.folder).fileSystemRepresentation : NULL)) { *error = fail(@"%@ is incomplete. Add its package again.", game.name); return NO; }
        daisy_engine64.use(w);
        daisy_app_name_at = w->app_name;
        daisy_steam_appid_at = w->steam_appid;
        daisy_args_at = w->args;
        daisy_wide = YES;
        return chosen(game, start);
    }
    const daisy_game *g = entry ? entry(&engine, sizeof engine) : NULL;
    if (!g || g->magic != DAISY_GAME_MAGIC || g->size != sizeof *g || !fits(g->abi)) { *error = fail(@"%@ was made for another version of Transplant.", game.name); return NO; }
    daisy_modules_at = g->modules;
    daisy_api_args_at = g->api_args;
    daisy_napi_args_at = g->napi_args;
    daisy_steam_appid_at = g->steam_appid;
    daisy_program_exe_at = g->program_exe;
    daisy_app_name_at = g->app_name;
    daisy_movies_dir_at = g->movies_dir;
    daisy_bundle_id_at = g->bundle_id;
    daisy_args_at = g->args;
    daisy_ways_at = g->ways;
    daisy_wide = NO;
    return chosen(game, start);
}

// ---------------------------------------------------------------- the one that runs

NSString *daisy_running(void) { return running; }
BOOL daisy_running_ended(void) { return ended; }
BOOL daisy_running_spent(void) { return spent; }
void daisy_library_spent(void) { spent = YES; }
void daisy_library_started(void) {
    running = chosenGame.bundleIdentifier;
    renamed(running);
    ended = NO;
    NSMutableDictionary *played = [[NSUserDefaults.standardUserDefaults dictionaryForKey:playedKey] mutableCopy] ?: [NSMutableDictionary dictionary];
    if (running) played[running] = [NSDate date];
    [NSUserDefaults.standardUserDefaults setObject:played forKey:playedKey];
}
void daisy_library_begin(void) {                    // for ios/LibraryUI.m: nothing is chosen yet, unless a game has the process
    if (!running) { chosenGame = nil; chosenSettings = nil; macStart = NULL; }
    for (NSURL *u in [fm() contentsOfDirectoryAtURL:packages() includingPropertiesForKeys:nil options:0 error:nil])     // of an import that was cut off
        if ([u.lastPathComponent hasPrefix:@".new-"] || [u.lastPathComponent hasPrefix:@".old-"]) [fm() removeItemAtURL:u error:nil];
}
void daisy_library_over(void) { ended = YES; }
