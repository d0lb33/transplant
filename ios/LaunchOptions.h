#pragma once
// The options a program starts with: those of the build, or the line the player wrote in the launcher's settings.
#import <Foundation/Foundation.h>

static NSString *const daisyOptionsKey = @"DaisyLaunchOptions";
enum { daisyOptionsLongest = 1000 };      // in characters; the 64-bit runtime keeps the whole command line in 4 KB

// Settings of one game. The touch controls and what is shown are the app's.
#ifdef DAISY_LIBRARY_HOST
NSUserDefaults *daisy_game_defaults(void);      // ios/Library.m
#else
static inline NSUserDefaults *daisy_game_defaults(void) { return NSUserDefaults.standardUserDefaults; }
#endif
const char *daisy_built_options(void);    // separated by commas (build_ios.py --args); NULL where there is no program

// Spaces separate options and quotes keep one together, as in a Windows shortcut. Everything else stays, a backslash too.
static inline NSArray<NSString *> *daisy_split_options(NSString *line) {
    NSMutableArray *all = [NSMutableArray array];
    NSMutableString *one = nil;
    BOOL quoted = NO;
    for (NSUInteger i = 0; i < line.length; i++) {
        unichar c = [line characterAtIndex:i];
        if (!quoted && [NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:c]) {
            if (one.length) [all addObject:one];
            one = nil;
            continue;
        }
        if (!one) one = [NSMutableString string];
        if (c == '"') quoted = !quoted; else [one appendString:[line substringWithRange:NSMakeRange(i, 1)]];
    }
    if (one.length) [all addObject:one];
    return all;
}
static inline NSArray<NSString *> *daisy_split_built(NSString *built) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *one in [built ?: @"" componentsSeparatedByString:@","]) if (one.length) [all addObject:one];
    return all;
}
static inline NSArray<NSString *> *daisy_built_list(void) { const char *built = daisy_built_options(); return daisy_split_built(built ? @(built) : nil); }
static inline NSString *daisy_options_line(NSArray<NSString *> *all) {
    NSMutableArray *words = [NSMutableArray array];
    for (NSString *one in all) [words addObject:[one containsString:@" "] ? [NSString stringWithFormat:@"\"%@\"", one] : one];
    return [words componentsJoinedByString:@" "];
}
// What a game of the library was built with, separated by commas. The library knows it once the game has been loaded.
static NSString *const daisyBuiltKey = @"DaisyBuiltOptions";

// The player's line, or nil while the build's options are used.
static inline NSString *daisy_own_options(void) { return [daisy_game_defaults() stringForKey:daisyOptionsKey]; }
// A line that says the same as the build is not kept, so the options of a later build are used.
static NSString *const daisyOptionsAtKey = @"DaisyLaunchOptionsChanged";       // ms since 1970: the later change wins between devices (ios/SyncLink.h)
static inline void daisy_keep_options_in(NSUserDefaults *settings, NSArray<NSString *> *built, NSString *line) {
    [settings setObject:@(MAX((long long)(NSDate.date.timeIntervalSince1970 * 1000), [[settings objectForKey:daisyOptionsAtKey] longLongValue] + 1)) forKey:daisyOptionsAtKey];
    if (!line || [daisy_split_options(line) isEqual:built]) [settings removeObjectForKey:daisyOptionsKey];
    else [settings setObject:line forKey:daisyOptionsKey];
}
static inline void daisy_keep_options(NSString *line) { daisy_keep_options_in(daisy_game_defaults(), daisy_built_list(), line); }
// What a small program that only starts the game gives it (tools/unreal_starter.py). An Unreal game can need them to find its files, so
// they are there whatever the player writes. info: of the app, or of the game's package in the library.
static inline NSArray<NSString *> *daisy_starter_options(NSDictionary *info) {
    NSArray *all = info[@"DaisyStarterOptions"];
    if (![all isKindOfClass:NSArray.class]) return @[];
    for (id one in all) if (![one isKindOfClass:NSString.class]) return @[];
    return all;
}
static inline NSString *daisy_starter_note(NSDictionary *info) {
    NSArray *first = daisy_starter_options(info);
    return first.count ? [NSString stringWithFormat:@" The game’s starter always adds %@ in front.", daisy_options_line(first)] : @"";
}
// Those first. A player who wrote them too gets them once.
static inline NSArray<NSString *> *daisy_with_starter(NSArray<NSString *> *first, NSArray<NSString *> *own) {
    BOOL there = own.count >= first.count;
    for (NSUInteger i = 0; there && i < first.count; i++) there = [own[i] caseInsensitiveCompare:first[i]] == NSOrderedSame;
    return there ? own : [first arrayByAddingObjectsFromArray:own];
}
// The Transplant app of the Mac starts the game with the options that are on its page there (Port.open in app/transplant). They are kept, so
// that the game has them too when it is opened from the Finder. true: this start leaves the mods out.
static inline BOOL daisy_from_transplant(void) {
    const char *line = getenv("DAISY_OPTIONS");
    if (line) daisy_keep_options(@(line));
    return getenv("DAISY_NO_MODS") != NULL;
}
// Fills av with at most max options for a program that starts now, and says in the log which. They stay in memory.
static inline int daisy_start_options(char **av, int max) {
    NSString *own = daisy_own_options();
    if (own.length > daisyOptionsLongest) own = [own substringToIndex:daisyOptionsLongest];
    NSArray<NSString *> *first = daisy_starter_options(NSBundle.mainBundle.infoDictionary), *all = daisy_with_starter(first, own ? daisy_split_options(own) : daisy_built_list());
    int n = 0;
    for (NSString *one in all) if (n < max && one.UTF8String) av[n++] = strdup(one.UTF8String);
    if (own || n) fprintf(stderr, "DAISY launch options%s%s: %s\n", own ? ", changed in the app" : "", first.count ? ", after the starter's" : "", n ? daisy_options_line(all).UTF8String : "none");
    return n;
}
