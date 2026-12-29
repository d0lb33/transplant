#import "Engine.h"
#import "GameSign.h"
#import "game_import.h"
#include <dlfcn.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>
#undef mainBundle       // the app's, not the game's (runtime/game_library.h)

static NSString *const madeKey = @"TransplantMade", *const starterKey = @"TransplantStarter", *const toldKey = @"DaisyEngineTold";
static NSDictionary *mine;                                  // the Info.plist of the engine that runs
static NSString *fell;                                      // why the one in Now does not
static BOOL updated;
static atomic_bool waits, lives;

static NSError *fail(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static NSError *fail(NSString *format, ...) {
    va_list a;
    va_start(a, format);
    NSString *s = [[NSString alloc] initWithFormat:format arguments:a];
    va_end(a);
    return [NSError errorWithDomain:@"DaisyEngine" code:1 userInfo:@{NSLocalizedDescriptionKey: s}];
}
static NSFileManager *fm(void) { return NSFileManager.defaultManager; }
static NSURL *folder(void) { return [[fm() URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"Engine" isDirectory:YES]; }
static NSURL *now(void) { return [folder() URLByAppendingPathComponent:@"Now" isDirectory:YES]; }
static NSURL *codeIn(NSURL *place) { return [place URLByAppendingPathComponent:@"engine.dylib"]; }
static NSDictionary *infoIn(NSURL *place) { return [NSDictionary dictionaryWithContentsOfURL:[place URLByAppendingPathComponent:@"Info.plist"] error:nil]; }
static long long number(NSDictionary *info, NSString *key) { id n = info[key]; return [n isKindOfClass:NSNumber.class] ? [n longLongValue] : 0; }
static NSDictionary *app(void) { return NSBundle.mainBundle.infoDictionary; }
static NSString *build(NSDictionary *info) { id b = info[@"CFBundleVersion"]; return [b isKindOfClass:NSString.class] && [b length] < 20 ? b : @"0"; }

/* ios/Starter.m calls this. Its place on the disk says which one it is. What is read now is of this one: another can take its place while it runs. */
extern int main(int argc, char **argv);
__attribute__((visibility("default"), used)) int transplant_engine_start(int argc, char **argv, const char *why) {
    @autoreleasepool {
        Dl_info at = {0};
        if (dladdr((const void *)transplant_engine_start, &at) && at.dli_fname) {
            NSURL *place = [NSURL fileURLWithPath:@(at.dli_fname)].URLByDeletingLastPathComponent;
            updated = [place.lastPathComponent isEqual:@"Now"] && [place.URLByDeletingLastPathComponent.lastPathComponent isEqual:@"Engine"];
            if (updated) mine = infoIn(place);
        }
        if (why && !updated) fell = @(why);
    }
    return main(argc, argv);
}

BOOL daisy_engine_can(void) { return number(app(), starterKey) > 0; }
NSString *daisy_engine_number(void) { return build(mine ?: app()); }
NSString *daisy_engine_app_number(void) { return build(app()); }
NSDictionary *daisy_engine_about(void) {
    if (!daisy_engine_can()) return @{};
    NSMutableDictionary *me = [@{@"build": daisy_engine_number(), @"made": @(number(mine ?: app(), madeKey)), @"starter": @(number(app(), starterKey)), @"shell": app()[@"TransplantShell"] ?: @""} mutableCopy];
    if (fell && !waits) { me[@"failed"] = @(number(infoIn(now()), madeKey)); me[@"why"] = fell; }
    return me;
}
NSString *daisy_engine_failure(void) {
    long long which = fell && !waits ? number(infoIn(now()), madeKey) : 0;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if (!which || [[d objectForKey:toldKey] isEqual:@(which)]) return nil;
    [d setObject:@(which) forKey:toldKey];
    return fell;
}

/* Why this one cannot run in this app, or nil. */
static NSString *misfit(NSDictionary *info) {
    if (number(info, @"TransplantEngine") != 1 || !number(info, madeKey) || !number(info, starterKey)) return @"It is not a complete Transplant update. Send it from your Mac again.";
    if (number(info, starterKey) > number(app(), starterKey)) return @"It needs a newer Transplant app. Make the app on your Mac, send it here and install it. Your games and saves stay.";
    NSArray *platforms = info[@"CFBundleSupportedPlatforms"], *own = app()[@"CFBundleSupportedPlatforms"];
    if (own && ![own isEqual:platforms]) return @"It was made for another kind of device.";
    NSArray<NSString *> *v = [info[@"MinimumOSVersion"] isKindOfClass:NSString.class] ? [info[@"MinimumOSVersion"] componentsSeparatedByString:@"."] : @[];
    NSOperatingSystemVersion least = {v.count ? v[0].integerValue : 0, v.count > 1 ? v[1].integerValue : 0, v.count > 2 ? v[2].integerValue : 0};
    if (![NSProcessInfo.processInfo isOperatingSystemAtLeastVersion:least]) return [NSString stringWithFormat:@"It needs iOS %@. Update this device first.", info[@"MinimumOSVersion"]];
    return nil;
}
BOOL daisy_engine_take(NSURL *file, NSString *sum, NSError **error) {
    if (!daisy_engine_can()) { *error = fail(@"This Transplant cannot be updated like this. Install the new app."); return NO; }
    if (daisy_sign_team() && !daisy_sign_name()) { *error = fail(@"Add your signing certificate on this device first, then send the update again. Transplant signs its update with it."); return NO; }
    NSURL *fresh = [folder() URLByAppendingPathComponent:[@"New-" stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
    int fd = open(file.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (fd < 0) { *error = fail(@"The update could not be opened: %s", strerror(errno)); return NO; }
    BOOL ok = [fm() createDirectoryAtURL:fresh withIntermediateDirectories:YES attributes:nil error:error] && daisy_unpack_game(fd, fresh, error);
    close(fd);
    NSDictionary *info = ok ? infoIn(fresh) : nil;
    if (ok) {
        NSString *why = misfit(info);
        if (!why && ![fm() fileExistsAtPath:codeIn(fresh).path]) why = @"It is not a complete Transplant update. Send it from your Mac again.";
        if (!why && number(info, madeKey) <= number(mine ?: app(), madeKey)) why = [NSString stringWithFormat:@"Transplant %@ on this device is as new or newer.", daisy_engine_number()];
        if (why) { *error = fail(@"The update cannot be used. %@", why); ok = NO; }
    }
    ok = ok && daisy_sign(codeIn(fresh), @"engine", error);
    if (ok && sum) [sum writeToURL:[fresh URLByAppendingPathComponent:@"Sent"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    /* The two change places in one step, so that there is always one that is complete. The old one's count of starts goes with it. */
    if (ok && renamex_np(fresh.fileSystemRepresentation, now().fileSystemRepresentation, RENAME_SWAP) &&
        (errno != ENOENT || rename(fresh.fileSystemRepresentation, now().fileSystemRepresentation))) { ok = NO; *error = fail(@"The update could not be kept: %s", strerror(errno)); }
    [fm() removeItemAtURL:fresh error:nil];
    if (!ok) { fprintf(stderr, "Transplant engine: an update was not taken: %s\n", (*error).localizedDescription.UTF8String); return NO; }
    waits = YES;
    fprintf(stderr, "Transplant engine: %s is here and runs from the next start on, in place of %s\n", build(info).UTF8String, daisy_engine_number().UTF8String);
    return YES;
}
BOOL daisy_engine_has(NSString *sum) {
    return sum && (updated || waits) && [[NSString stringWithContentsOfURL:[now() URLByAppendingPathComponent:@"Sent"] encoding:NSUTF8StringEncoding error:nil] isEqual:sum];
}
BOOL daisy_engine_waits(void) { return waits; }

static void says(void) {                 // once in every log, which a game that starts at once has too
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fprintf(stderr, "Transplant engine: %s, %s%s%s\n", daisy_engine_number().UTF8String, updated ? "an update" : "the app's own", fell ? ". The update does not run: " : "", fell.UTF8String ?: "");
    });
}
void daisy_engine_check(void) {
    if (!daisy_engine_can()) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (NSURL *u in [fm() contentsOfDirectoryAtURL:folder() includingPropertiesForKeys:nil options:0 error:nil])
            if ([u.lastPathComponent hasPrefix:@"New-"]) [fm() removeItemAtURL:u error:nil];
        if (!updated && !waits && number(infoIn(now()), madeKey) <= number(app(), madeKey)) [fm() removeItemAtURL:now() error:nil];      // the app was installed after it
        says();
    });
    NSURL *code = codeIn(now());
    if (![fm() fileExistsAtPath:code.path] || daisy_signed(code) || (daisy_sign_team() && !daisy_sign_name())) return;
    NSError *e = nil;
    if (!daisy_sign(code, @"engine", &e)) { fprintf(stderr, "Transplant engine: it could not be signed again: %s\n", e.localizedDescription.UTF8String); return; }
    [fm() removeItemAtURL:[now() URLByAppendingPathComponent:@"Tries"] error:nil];
    if (!updated) waits = YES;
}
void daisy_engine_lives(void) {
    if (daisy_engine_can()) says();
    if (updated && !waits && !atomic_exchange(&lives, YES)) [fm() removeItemAtURL:[now() URLByAppendingPathComponent:@"Tries"] error:nil];
}
