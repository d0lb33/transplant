// The store of control profiles, on a Mac: ios/ControlProfiles.m needs Foundation alone. Run by test_control_profiles.py.
#import "../../ios/ControlProfiles.h"
#include <assert.h>
#include <math.h>

static NSUserDefaults *defaults;
static NSDictionary *deck;
static DaisyControls *start(void) { return [[DaisyControls alloc] initWithDefaults:defaults decks:@[@[@"mouse", @"Trackpad", deck], @[@"wasd", @"Mouse and Keyboard", deck], @[@"both", @"Gamepad and Keys", deck, @YES]] globalName:@"Global"]; }
static void clear(void) { for (NSString *k in defaults.dictionaryRepresentation) [defaults removeObjectForKey:k]; }

int main(void) { @autoreleasepool {
    NSString *suite = [@"local.transplant.profiles." stringByAppendingString:NSUUID.UUID.UUIDString];
    defaults = [[NSUserDefaults alloc] initWithSuiteName:suite];
    deck = @{@"version": @1, @"items": @[@{@"kind": @"trackpad", @"x": @.7}]};

    // Nothing was set: the standard pad
    __block DaisyControls *all = start();
    assert(all.global.mode == 1 && all.global.floats && all.global.haptics && all.global.pad && fabs(all.global.opacity - .84) < 1e-6 && !all.global.layout && !all.global.deck);
    assert(all.fixed.count == 4 && all.fixed[0].fixed && !all.made.count && [all.global same:all.fixed[0]]);
    DaisyProfile *wasd = [all profile:@"preset.wasd"];
    assert(!wasd.pad && wasd.mode == 0 && [wasd.deck isEqual:deck] && [wasd.name isEqual:@"Mouse and Keyboard"]);

    // What was set before there were profiles, and the older two switches
    clear();
    NSDictionary *layout = @{@"wide": @{@"Left Stick": @{@"x": @.25, @"y": @.5, @"size": @1.5}, @"View": @{@"hidden": @YES}}, @"narrow": @{@"Menu": @{@"x": @.1, @"y": @.9}}};
    [defaults setObject:layout forKey:@"DaisyPadLayout"];
    [defaults setInteger:2 forKey:@"DaisyPadMode"]; [defaults setBool:NO forKey:@"DaisyPadFloat"]; [defaults setBool:NO forKey:@"DaisyPadHaptics"]; [defaults setFloat:.4f forKey:@"DaisyPadOpacity"];
    all = start();
    assert([all.global.layout isEqual:layout] && all.global.mode == 2 && !all.global.floats && !all.global.haptics && fabs(all.global.opacity - .4) < 1e-6);
    [defaults setInteger:0 forKey:@"DaisyPadMode"];
    assert(start().global.mode == 2 && [defaults objectForKey:@"DaisyPadLayout"]);          // once; the old ones stay where they were
    clear(); [defaults setBool:NO forKey:@"DaisyPadShow"]; assert(start().global.mode == 3);
    clear(); [defaults setBool:NO forKey:@"DaisyPadAuto"]; assert(start().global.mode == 0);

    // Made, renamed, shared, changed, deleted; and all of it again after a restart
    clear(); all = start();
    __block int news = 0;
    [NSNotificationCenter.defaultCenter addObserverForName:DaisyControlsChanged object:nil queue:nil usingBlock:^(NSNotification *n) { (void)n; news++; }];
    DaisyProfile *a = [all add:all.global named:@"  Racing\n"], *b = [all add:a named:@"racing"];
    assert([a.name isEqual:@"Racing"] && [b.name isEqual:@"racing (2)"] && news == 2);
    assert([[all add:a named:@"Global"].name isEqual:@"Global (2)"] && all.made.count == 3);
    assert(![all rename:a.ident to:@"  "] && ![all rename:DaisyGlobal to:@"X"] && ![all rename:@"preset.wasd" to:@"X"] && ![all rename:nil to:@"X"]);
    assert([all rename:a.ident to:@"RACING (2)"] && [[all profile:a.ident].name isEqual:@"RACING (2) (2)"] && [all rename:a.ident to:@"Karts"]);
    assert([[all add:a named:[@"" stringByPaddingToLength:90 withString:@"é😀" startingAtIndex:0]].name length] <= 41);
    a = [all profile:a.ident];
    a.deck = deck; a.opacity = 7; a.mode = 0; a.layout = layout;
    assert(![all profile:a.ident].deck);                                                    // a copy until it is kept
    [all keep:a];
    [all choose:a.ident for:@"game.one" title:@"One"]; [all choose:a.ident for:@"game.two" title:@"Two"]; [all choose:DaisyGlobal for:@"game.three" title:@"Three"];
    [all choose:@"p.nothing" for:@"game.four" title:@"Four"]; [all choose:a.ident for:nil title:nil];
    for (int again = 0; again < 2; again++) {
        assert([[all profile:a.ident].deck isEqual:deck] && [all profile:a.ident].opacity == 1 && [[all profile:a.ident].layout isEqual:layout]);
        assert(([[all gamesOf:a.ident] isEqual:@[@"game.one", @"game.two"]]) && [[all titleOf:@"game.two"] isEqual:@"Two"] && ![all choiceOf:@"game.four"]);
        all.here = ^{ return [NSSet setWithObject:@"game.one"]; };      // Two was removed: not named, but its choice waits for it
        assert(([[all gamesOf:a.ident] isEqual:@[@"game.one"]]) && [[all choiceOf:@"game.two"] isEqual:a.ident]);
        all.here = nil;
        // Recommended until the player chooses, also if Global is the choice
        assert([[all usedBy:@"game.four" start:@"preset.wasd"].ident isEqual:@"preset.wasd"] && [[all usedBy:@"game.four" start:@"preset.unknown"].ident isEqual:DaisyGlobal]);
        assert([[all usedBy:@"game.three" start:@"preset.wasd"].ident isEqual:DaisyGlobal] && [[all usedBy:@"game.one" start:@"preset.wasd"].ident isEqual:a.ident]);
        all = start();
    }
    [all choose:nil for:@"game.three" title:nil];
    assert([[all usedBy:@"game.three" start:@"preset.wasd"].ident isEqual:@"preset.wasd"]);
    DaisyProfile *fixed = [all profile:@"preset.wasd"]; fixed.opacity = .1; [all keep:fixed];
    assert(fabs([all profile:@"preset.wasd"].opacity - .84) < 1e-6);

    // Global takes over another one, and what it was stays
    DaisyProfile *g = all.global; g.opacity = .3; [all keep:g];
    NSUInteger count = all.made.count;
    assert([[all makeGlobal:a.ident] isEqual:@"Earlier Global"] && all.made.count == count + 1 && [all.global.deck isEqual:deck] && [all.global.name isEqual:@"Global"]);
    assert(![all makeGlobal:@"preset.gamepad"] && ![all makeGlobal:DaisyGlobal] && all.made.count == count + 1);      // a.ident is still like it
    [all remove:a.ident]; [all remove:DaisyGlobal]; [all remove:@"preset.wasd"]; [all remove:nil];
    assert(![all profile:a.ident] && ![all choiceOf:@"game.one"] && [all profile:DaisyGlobal] && all.fixed.count == 4);

    // The quick switch: to the other kind at first, then between the last two, also after a restart
    clear(); all = start();
    NSString *(^used)(NSString *) = ^(NSString *s) { return [all usedBy:@"g" start:s].ident; }, *(^other)(NSString *) = ^(NSString *s) { return [all otherOf:@"g" start:s].ident; };
    void (^tap)(NSString *) = ^(NSString *s) { [all switch:other(s) for:@"g" title:@"G" start:s]; };
    assert([all profile:@"preset.both"].pad && [all profile:@"preset.both"].mode == 1 && [all profile:@"preset.both"].deck);
    assert([other(nil) isEqual:@"preset.wasd"] && [other(@"preset.wasd") isEqual:DaisyGlobal] && [other(@"preset.mouse") isEqual:DaisyGlobal]);
    tap(nil); assert([used(nil) isEqual:@"preset.wasd"] && [other(nil) isEqual:DaisyGlobal]);
    tap(nil); assert([used(nil) isEqual:DaisyGlobal] && [other(nil) isEqual:@"preset.wasd"]);
    [all switch:@"preset.both" for:@"g" title:@"G" start:nil]; all = start();
    assert([used(nil) isEqual:@"preset.both"] && [other(nil) isEqual:DaisyGlobal] && [[all titleOf:@"g"] isEqual:@"G"]);
    [all switch:@"preset.both" for:@"g" title:@"G" start:nil]; [all switch:@"p.none" for:@"g" title:@"G" start:nil];      // the same again, and one that is gone
    assert([used(nil) isEqual:@"preset.both"] && [other(nil) isEqual:DaisyGlobal]);
    DaisyProfile *mine = [all add:[all profile:@"preset.both"] named:@"Mine"];
    [all choose:mine.ident for:@"g" title:@"G"]; assert([other(nil) isEqual:DaisyGlobal]);  // a copy that a change made leaves the pair alone
    [all set:@"g" switchesTo:@"preset.mouse"]; assert([other(nil) isEqual:@"preset.mouse"]); tap(nil); assert([other(nil) isEqual:mine.ident]);
    [all remove:mine.ident]; assert([other(nil) isEqual:DaisyGlobal]);                      // deleted: the guess again
    [all set:@"g" switchesTo:used(nil)]; assert(![other(nil) isEqual:used(nil)]);
    g = all.global; g.pad = NO; g.deck = deck; [all keep:g]; assert([other(nil) isEqual:@"preset.gamepad"]);      // keys in Global are no gamepad to go to
    assert([all otherOf:nil start:nil] && [all otherOf:@"new" start:@"preset.gone"]);

    // Damaged: nothing of this may end the app, and what can be read is kept
    NSArray *junk = @[@"text", @42, @[], @[@1, @{}], @{}, NSDate.date, [NSData data], @{@"wide": @7, @"narrow": @[@1]}, @{@"wide": @{@"Menu": @"x"}}, @(NAN), @(INFINITY), @-1e300, @{@"global": @3, @"profiles": @[], @"games": @"x", @"titles": @9}];
    for (id j in junk) for (NSString *k in @[@"DaisyControlProfiles", @"DaisyPadLayout", @"DaisyPadMode", @"DaisyPadShow", @"DaisyPadOpacity", @"DaisyPadFloat"]) {
        clear(); [defaults setObject:j forKey:k];
        DaisyProfile *p = start().global;
        assert(p.mode >= 0 && p.mode <= 3 && p.opacity >= .05 && p.opacity <= 1);
    }
    for (id j in junk) {
        clear();
        [defaults setObject:@{@"global": @{@"mode": j, @"opacity": j, @"layout": j, @"deck": j, @"name": j, @"floats": j, @"pad": j, @"base": j},
            @"profiles": @{@"p.1": j, @"p.2": @{@"name": j, @"layout": @{@"wide": @{@"Menu": @{@"x": j, @"y": j, @"size": j, @"hidden": j}}}}, @"p.3": @{@"name": @"Good", @"opacity": @.5}, @"global": @{}, @"preset.wasd": @{}},
            @"games": @{@"g": j, @"h": @"p.3"}, @"titles": @{@"g": j}, @"others": @{@"g": j, @"h": @"p.3"}} forKey:@"DaisyControlProfiles"];
        all = start();
        assert([[all usedBy:@"h" start:nil].name isEqual:@"Good"] && [all usedBy:@"g" start:nil] && [all titleOf:@"g"] && [all otherOf:@"g" start:nil] && ![[all otherOf:@"h" start:nil].ident isEqual:@"p.3"] && [all profile:@"p.2"].name.length);
        [all keep:all.global]; [all add:[all profile:@"p.2"] named:nil];
    }
    NSDictionary *clean = daisy_clean_layout(@{@"wide": @{@"Menu": @{@"x": @9, @"y": @-3, @"size": @99}, @"View": @{@"size": @0}, @"LT": @{@"x": @.5}, @"RT": @{@"size": @.01}}});
    assert(([clean isEqual:@{@"wide": @{@"Menu": @{@"x": @1, @"y": @0, @"size": @1.6}, @"RT": @{@"size": @.6}}}]));
    NSMutableData *large = [NSMutableData dataWithLength:1 << 20];
    clear(); [defaults setObject:@{@"global": @{@"deck": @{@"x": large}}} forKey:@"DaisyControlProfiles"]; assert(!start().global.deck);

    // Which games have a recommendation, by their EXE
    NSString *why = nil;
    assert([daisy_controls_start(@"left4dead2.exe", nil, nil, &why) isEqual:@"preset.wasd"] && why.length);
    assert([daisy_controls_start(@"bin/Left4Dead.EXE", nil, @"-novid", NULL) isEqual:@"preset.wasd"] && [daisy_controls_start(@"C:\\x\\DeadIslandGame.exe", nil, nil, NULL) isEqual:@"preset.wasd"]);
    assert(!daisy_controls_start(@"left4dead.exe", nil, @"-noip,+exec,360Controller.cfg", &why) && !why);
    assert(!daisy_controls_start(@"LANoire.exe", nil, nil, NULL) && !daisy_controls_start(nil, nil, nil, NULL) && !daisy_controls_start(@"", @"", @"", NULL));
    assert([daisy_controls_start(@"other.exe", @"mouse", nil, &why) isEqual:@"preset.mouse"] && !why);
    assert([daisy_controls_start(@"DeadIslandGame.exe", @"wasd", nil, &why) isEqual:@"preset.wasd"] && why);

    [defaults removePersistentDomainForName:suite];
    puts("Passed control profiles");
    return 0;
} }
