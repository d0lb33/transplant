#import "ControlProfiles.h"
#include <TargetConditionals.h>
#include <math.h>

NSString *const DaisyControlsChanged = @"DaisyControlsChanged", *const DaisyGlobal = @"global";
NSString *const DaisyProgramKey = @"DaisyProgram", *const DaisyControlsStartKey = @"DaisyControlsStart";
static NSString *const storeKey = @"DaisyControlProfiles", *const fixedStart = @"preset.", *const gamepad = @"preset.gamepad", *const keyboard = @"preset.wasd";
enum { longestName = 40, mostProfiles = 5000, mostPieces = 200, largestDeck = 1 << 17 };

// ---------------------------------------------------------------- what may be in it

static NSDictionary *dictionary(id v) { return [v isKindOfClass:NSDictionary.class] ? v : nil; }
static NSString *string(id v) { return [v isKindOfClass:NSString.class] ? v : nil; }
static double number(id v, double low, double high, double usual) {
    double d = [v isKindOfClass:NSNumber.class] ? [v doubleValue] : NAN;
    return isfinite(d) ? MIN(MAX(d, low), high) : usual;
}
static BOOL yes(id v, BOOL usual) { return [v isKindOfClass:NSNumber.class] ? [v boolValue] : usual; }
static NSString *cleanName(id v) {
    NSString *s = [[string(v) componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
    s = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (s.length > longestName) s = [[s substringToIndex:[s rangeOfComposedCharacterSequenceAtIndex:longestName].location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    return s.length ? s : nil;
}
NSDictionary *daisy_clean_layout(id saved) {
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    for (NSString *shape in @[@"wide", @"narrow"]) {
        NSMutableDictionary *pieces = [NSMutableDictionary dictionary];
        NSDictionary *from = dictionary(dictionary(saved)[shape]);
        for (id name in from) {
            NSDictionary *p = string(name) ? dictionary(from[name]) : nil;
            NSMutableDictionary *d = [NSMutableDictionary dictionary];
            double x = number(p[@"x"], 0, 1, NAN), y = number(p[@"y"], 0, 1, NAN), size = number(p[@"size"], .6, 1.6, 1);
            if (isfinite(x) && isfinite(y)) { d[@"x"] = @(x); d[@"y"] = @(y); }
            if (size != 1 && number(p[@"size"], 0, 1, 1) > 0) d[@"size"] = @(size);       // 0 was "not set"
            if (yes(p[@"hidden"], NO)) d[@"hidden"] = @YES;
            if (d.count && pieces.count < mostPieces) pieces[name] = d;
        }
        if (pieces.count) all[shape] = pieces;
    }
    return all.count ? all : nil;
}
/* The deck checks what is in it itself. Here it only has to be something that can be kept. */
static NSDictionary *cleanDeck(id v) {
    NSDictionary *d = dictionary(v);
    if (!d.count || ![NSPropertyListSerialization propertyList:d isValidForFormat:NSPropertyListBinaryFormat_v1_0]) return nil;
    return [NSPropertyListSerialization dataWithPropertyList:d format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil].length <= largestDeck ? d : nil;
}

@interface DaisyProfile ()
@property(nonatomic, readwrite) NSString *ident, *base;
@end
@implementation DaisyProfile
+ (DaisyProfile *)from:(NSDictionary *)saved ident:(NSString *)ident {
    DaisyProfile *p = [DaisyProfile new];
    p.ident = ident;
    p.name = cleanName(saved[@"name"]);
    p.mode = (int)number(saved[@"mode"], 0, 3, 1);
    p.floats = yes(saved[@"floats"], YES);
    p.haptics = yes(saved[@"haptics"], YES);
    p.pad = yes(saved[@"pad"], YES);
    p.opacity = number(saved[@"opacity"], .05, 1, .84);
    p.layout = daisy_clean_layout(saved[@"layout"]);
    p.deck = cleanDeck(saved[@"deck"]);
    p.base = [string(saved[@"base"]) hasPrefix:fixedStart] ? saved[@"base"] : nil;
    return p;
}
- (NSDictionary *)saved {
    NSMutableDictionary *d = [@{@"mode": @(_mode), @"floats": @(_floats), @"haptics": @(_haptics), @"pad": @(_pad), @"opacity": @(_opacity)} mutableCopy];
    if (_name) d[@"name"] = _name;
    if (_layout) d[@"layout"] = _layout;
    if (_deck) d[@"deck"] = _deck;
    if (_base) d[@"base"] = _base;
    return d;
}
- (BOOL)fixed { return [_ident hasPrefix:fixedStart]; }
- (id)copyWithZone:(NSZone *)zone {
    DaisyProfile *p = [[DaisyProfile allocWithZone:zone] init];
    p.ident = _ident; p.base = _base; p.name = _name; p.mode = _mode; p.floats = _floats; p.haptics = _haptics; p.pad = _pad;
    p.opacity = _opacity; p.layout = _layout; p.deck = _deck;
    return p;
}
- (BOOL)same:(DaisyProfile *)o {
    BOOL (^alike)(NSDictionary *, NSDictionary *) = ^BOOL(NSDictionary *a, NSDictionary *b) { return a.count ? [a isEqual:b] : !b.count; };
    return _mode == o.mode && _floats == o.floats && _haptics == o.haptics && _pad == o.pad && fabs(_opacity - o.opacity) < .001 && alike(_layout, o.layout) && alike(_deck, o.deck);
}
@end

// ---------------------------------------------------------------- the store

@implementation DaisyControls {
    NSUserDefaults *_defaults;
    NSMutableDictionary<NSString *, DaisyProfile *> *_profiles;     // the player's
    NSMutableDictionary<NSString *, NSString *> *_games, *_titles, *_others;    // by the game's bundle ID; others: what the quick switch goes to
    DaisyProfile *_global;
    NSString *_globalName;
}
- (instancetype)initWithDefaults:(NSUserDefaults *)defaults decks:(NSArray<NSArray *> *)decks globalName:(NSString *)name {
    if (!(self = [super init])) return nil;
    _defaults = defaults;
    _globalName = name;
    _profiles = [NSMutableDictionary dictionary];
    _games = [NSMutableDictionary dictionary];
    _titles = [NSMutableDictionary dictionary];
    _others = [NSMutableDictionary dictionary];
    NSMutableArray *fixed = [NSMutableArray arrayWithObject:[DaisyProfile from:@{@"name": @"Gamepad", @"base": gamepad} ident:gamepad]];
    for (NSArray *d in decks) {                             // a mouse and a keyboard stay in sight, and there is no gamepad in the way
        NSString *ident = [fixedStart stringByAppendingString:d[0]];
        BOOL both = d.count > 3 && [d[3] boolValue];        // keys beside a gamepad behave as the gamepad does
        [fixed addObject:[DaisyProfile from:@{@"name": d[1], @"mode": both ? @1 : @0, @"pad": @(both), @"deck": d[2], @"base": ident} ident:ident]];
    }
    _fixed = fixed;
    NSDictionary *all = dictionary([defaults objectForKey:storeKey]), *global = dictionary(all[@"global"]);
    for (id ident in dictionary(all[@"profiles"])) {
        NSDictionary *p = string(ident) ? dictionary(all[@"profiles"][ident]) : nil;
        if (!p || [ident isEqual:DaisyGlobal] || [ident hasPrefix:fixedStart] || _profiles.count >= mostProfiles) continue;
        DaisyProfile *one = _profiles[ident] = [DaisyProfile from:p ident:ident];
        one.name = one.name ?: @"Controls";
    }
    for (id game in dictionary(all[@"games"])) if (string(game) && string(all[@"games"][game])) _games[game] = all[@"games"][game];
    for (id game in dictionary(all[@"titles"])) if (string(game) && string(all[@"titles"][game])) _titles[game] = all[@"titles"][game];
    for (id game in dictionary(all[@"others"])) if (string(game) && string(all[@"others"][game])) _others[game] = all[@"others"][game];
    _global = global ? [DaisyProfile from:global ident:DaisyGlobal] : [self before];
    _global.name = name;
    if (!global) [self write];
    return self;
}
/* What the player had set before there were profiles. Those settings stay where they are, but nothing changes them any more. */
- (DaisyProfile *)before {
    id (^old)(NSString *) = ^id(NSString *key) { return [self->_defaults objectForKey:key]; };
    BOOL show = yes(old(@"DaisyPadShow"), !TARGET_OS_MACCATALYST), fades = yes(old(@"DaisyPadAuto"), YES);      // a Mac has no touch screen; two switches, before
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"mode"] = @((int)number(old(@"DaisyPadMode"), 0, 3, !show ? 3 : fades ? 1 : 0));
    d[@"floats"] = old(@"DaisyPadFloat");
    d[@"haptics"] = old(@"DaisyPadHaptics");
    d[@"opacity"] = old(@"DaisyPadOpacity");
    d[@"layout"] = old(@"DaisyPadLayout");
    d[@"base"] = gamepad;
    return [DaisyProfile from:d ident:DaisyGlobal];
}
- (void)write {
    NSMutableDictionary *profiles = [NSMutableDictionary dictionary];
    for (NSString *ident in _profiles) profiles[ident] = [_profiles[ident] saved];
    [_defaults setObject:@{@"version": @1, @"global": [_global saved], @"profiles": profiles, @"games": _games, @"titles": _titles, @"others": _others} forKey:storeKey];
}
- (void)changed { [self write]; [NSNotificationCenter.defaultCenter postNotificationName:DaisyControlsChanged object:self]; }

- (DaisyProfile *)global { return [_global copy]; }
- (NSArray<DaisyProfile *> *)made {
    return [_profiles.allValues sortedArrayUsingComparator:^NSComparisonResult(DaisyProfile *a, DaisyProfile *b) {
        NSComparisonResult r = [a.name localizedStandardCompare:b.name];
        return r ?: [a.ident compare:b.ident]; }];
}
- (DaisyProfile *)profile:(NSString *)ident {
    if ([ident isEqual:DaisyGlobal]) return self.global;
    for (DaisyProfile *p in _fixed) if ([p.ident isEqual:ident]) return [p copy];
    return ident ? [_profiles[ident] copy] : nil;
}
- (NSString *)choiceOf:(NSString *)game { NSString *c = game ? _games[game] : nil; return [self profile:c] ? c : nil; }
- (DaisyProfile *)usedBy:(NSString *)game start:(NSString *)start { return [self profile:[self choiceOf:game]] ?: [self profile:start] ?: self.global; }
- (void)choose:(NSString *)ident for:(NSString *)game title:(NSString *)title {
    if (!game.length || (ident && ![self profile:ident])) return;
    _games[game] = ident;
    _titles[game] = ident ? cleanName(title) : nil;
    [self changed];
}
- (DaisyProfile *)otherOf:(NSString *)game start:(NSString *)start {
    DaisyProfile *used = [self usedBy:game start:start];
    DaisyProfile *(^different)(NSString *) = ^DaisyProfile *(NSString *ident) { return ident && ![ident isEqual:used.ident] ? [self profile:ident] : nil; };
    DaisyProfile *kept = game ? different(_others[game]) : nil;
    if (kept) return kept;
    if (used.pad && !used.deck.count) return different(start) ?: different(keyboard) ?: different(gamepad);
    DaisyProfile *global = different(DaisyGlobal);          // a gamepad that the player arranged goes before the standard one
    BOOL plain = global.pad && !global.deck.count;
    return (plain ? global : nil) ?: different(gamepad) ?: global;
}
- (void)switch:(NSString *)ident for:(NSString *)game title:(NSString *)title start:(NSString *)start {
    NSString *was = [self usedBy:game start:start].ident;
    if (!game.length || ![self profile:ident]) return;
    if (![ident isEqual:was]) _others[game] = was;
    [self choose:ident for:game title:title];
}
- (void)set:(NSString *)game switchesTo:(NSString *)ident {
    if (!game.length || (ident && ![self profile:ident])) return;
    _others[game] = ident;
    [self changed];
}
- (NSArray<NSString *> *)gamesOf:(NSString *)ident {
    NSSet *here = self.here ? self.here() : nil;
    return [[self allOf:ident] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *g, NSDictionary *d) { (void)d; return !here || [here containsObject:g]; }]];
}
- (NSArray<NSString *> *)allOf:(NSString *)ident {
    return [[_games keysOfEntriesPassingTest:^BOOL(NSString *g, NSString *i, BOOL *stop) { (void)g; (void)stop; return [i isEqual:ident]; }].allObjects
        sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) { return [[self titleOf:a] localizedStandardCompare:[self titleOf:b]]; }];
}
- (NSString *)titleOf:(NSString *)game { return _titles[game] ?: game; }
- (void)keep:(DaisyProfile *)p {
    if (p.fixed || ![self profile:p.ident]) return;
    DaisyProfile *clean = [DaisyProfile from:[p saved] ident:p.ident];
    if ([p.ident isEqual:DaisyGlobal]) { _global = clean; clean.name = _globalName; }
    else { clean.name = clean.name ?: _profiles[p.ident].name; _profiles[p.ident] = clean; }
    [self changed];
}
/* A name that no other profile has. */
- (NSString *)freeName:(NSString *)name except:(NSString *)ident {
    NSMutableSet *taken = [NSMutableSet setWithObject:_globalName.lowercaseString];
    for (DaisyProfile *p in [_profiles.allValues arrayByAddingObjectsFromArray:_fixed]) if (![p.ident isEqual:ident]) [taken addObject:p.name.lowercaseString ?: @""];
    NSString *base = cleanName(name) ?: @"Controls", *free = base;
    for (int n = 2; [taken containsObject:free.lowercaseString]; n++) free = [NSString stringWithFormat:@"%@ (%d)", base, n];
    return free;
}
- (DaisyProfile *)add:(DaisyProfile *)from named:(NSString *)name {
    NSString *ident = [@"p." stringByAppendingString:NSUUID.UUID.UUIDString];
    DaisyProfile *p = _profiles[ident] = [DaisyProfile from:[from saved] ident:ident];
    p.name = [self freeName:name except:ident];
    [self changed];
    return [p copy];
}
- (BOOL)rename:(NSString *)ident to:(NSString *)name {
    DaisyProfile *p = ident ? _profiles[ident] : nil;
    if (!p || !cleanName(name)) return NO;
    p.name = [self freeName:name except:ident];
    [self changed];
    return YES;
}
- (void)remove:(NSString *)ident {
    if (!ident || !_profiles[ident]) return;
    for (NSString *game in [self allOf:ident]) { _games[game] = nil; _titles[game] = nil; }
    [_others removeObjectsForKeys:[_others allKeysForObject:ident]];
    _profiles[ident] = nil;
    [self changed];
}
- (NSString *)makeGlobal:(NSString *)ident {
    DaisyProfile *p = [self profile:ident], *was = _global;
    if (!p || [ident isEqual:DaisyGlobal]) return nil;
    BOOL kept = NO;
    for (DaisyProfile *o in [_profiles.allValues arrayByAddingObjectsFromArray:_fixed]) kept |= [o same:was];
    NSString *name = kept ? nil : [self add:was named:[@"Earlier " stringByAppendingString:_globalName]].name;
    _global = [DaisyProfile from:[p saved] ident:DaisyGlobal];
    _global.name = _globalName;
    [self changed];
    return name;
}
@end

// ---------------------------------------------------------------- recommended for a game

/* By the EXE: whoever builds a game chooses its bundle ID, but not that. games/README.md says what each of these does with a
 * controller. A game that plays with one is not here, because Global has one. unless: a launch option that turns it on. */
static const struct { const char *program, *start, *unless, *why; } starts[] = {
    {"left4dead.exe", "wasd", "360controller", "Left 4 Dead plays with mouse and keyboard, unless its launch options have +exec 360controller.cfg. It then follows Global."},
    {"left4dead2.exe", "wasd", "360controller", "Left 4 Dead 2 plays with mouse and keyboard, unless its launch options have +exec 360controller.cfg. It then follows Global."},
    {"deadislandgame.exe", "wasd", NULL, "Dead Island starts with mouse and keyboard. If you choose Xbox controller in its own options, under Controls, use a gamepad here."},
};
NSString *daisy_controls_start(NSString *program, NSString *told, NSString *options, NSString **why) {
    NSString *exe = [[string(program) componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/\\"]].lastObject lowercaseString];
    NSString *own = string(told).length ? [fixedStart stringByAppendingString:told] : nil;      // the build knows best
    if (why) *why = nil;
    for (size_t i = 0; i < sizeof starts / sizeof *starts; i++) if ([exe isEqual:@(starts[i].program)]) {
        if (!own && starts[i].unless && [string(options) ?: @"" rangeOfString:@(starts[i].unless) options:NSCaseInsensitiveSearch].length) return nil;
        NSString *start = [fixedStart stringByAppendingString:@(starts[i].start)];
        if (why && (!own || [own isEqual:start])) *why = @(starts[i].why);
        return own ?: start;
    }
    return own;
}
