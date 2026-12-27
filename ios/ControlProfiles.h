/* The profiles of the on-screen controls: where every piece is and how it behaves, under a name, and which game uses which.
 *
 * Global is what a game uses until something else is chosen for it. Named profiles are the player's and can be shared by
 * several games. Those that come with Transplant are read-only: changing one makes a copy. A few games have a recommended
 * one, which counts only until the player chooses. In the app of a single game there is just that one game.
 *
 * Everything is one property list in NSUserDefaults. What is damaged in it is left out or brought into range. Foundation
 * only, so that tests/ios/test_control_profiles.py can run it. Main thread. */
#pragma once
#import <Foundation/Foundation.h>

extern NSString *const DaisyControlsChanged;            /* posted after every change */
extern NSString *const DaisyGlobal;                     /* the ident of Global */
extern NSString *const DaisyProgramKey, *const DaisyControlsStartKey;    /* Info.plist: the game's EXE, and its recommended start (tools/build_ios.py) */

@interface DaisyProfile : NSObject <NSCopying>
@property(nonatomic, readonly) NSString *ident;
@property(nonatomic, readonly) BOOL fixed;              /* comes with Transplant */
@property(nonatomic) NSString *name;
@property(nonatomic) int mode;                          /* Show: always, auto, minimal, off */
@property(nonatomic) BOOL floats, haptics, pad;         /* pad: the gamepad's pieces are there */
@property(nonatomic) double opacity;
@property(nonatomic, copy) NSDictionary *layout;        /* {wide, narrow}: {piece: {x, y, size, hidden}}; nil: all in their usual places */
@property(nonatomic, copy) NSDictionary *deck;          /* the trackpad and keys (ios/TouchDeck.h); nil: none */
@property(nonatomic, readonly) NSString *base;          /* the read-only one it began as; Reset goes back to that one's deck */
- (BOOL)same:(DaisyProfile *)other;                     /* they look and behave the same; names do not count */
@end

/* {wide, narrow} with only what makes sense: numbers in range, at most a few hundred pieces. nil for nothing. */
NSDictionary *daisy_clean_layout(id saved);

@interface DaisyControls : NSObject
/* decks: @[@[name, title, deck, gamepad], …], the starting points with a trackpad or keys, and whether they have the gamepad
 * too (NO if it is left out). The first time, what the player had set
 * before there were profiles becomes Global. */
- (instancetype)initWithDefaults:(NSUserDefaults *)defaults decks:(NSArray<NSArray *> *)decks globalName:(NSString *)name;
@property(nonatomic, readonly) DaisyProfile *global;
@property(nonatomic, readonly) NSArray<DaisyProfile *> *made, *fixed;       /* the player's by name, and Transplant's */
- (DaisyProfile *)profile:(NSString *)ident;            /* nil if there is none */
- (NSString *)choiceOf:(NSString *)game;                /* what the player chose for it, or nil */
/* start: the game's recommended profile (daisy_controls_start), or nil */
- (DaisyProfile *)usedBy:(NSString *)game start:(NSString *)start;
/* ident nil: back to what is recommended, or Global. title: the game's name, for the list of who uses a profile. */
- (void)choose:(NSString *)ident for:(NSString *)game title:(NSString *)title;
/* The quick switch: one tap goes from the profile in use to one other, and the next tap back. That one is what the player had
 * before or set with switchesTo, else a guess: what is recommended, or keys for a gamepad and a gamepad for keys. Never what is in use. */
- (DaisyProfile *)otherOf:(NSString *)game start:(NSString *)start;
- (void)switch:(NSString *)ident for:(NSString *)game title:(NSString *)title start:(NSString *)start;     /* the player chose it: what was in use is the other one now */
- (void)set:(NSString *)game switchesTo:(NSString *)ident;                     /* nil: back to the guess */
- (NSArray<NSString *> *)gamesOf:(NSString *)ident;     /* the games it was chosen for, of those that are here */
/* The games that are here, or nil for all. One that was removed keeps its choice for when it is added again. */
@property(nonatomic, copy) NSSet<NSString *> *(^here)(void);
- (NSString *)titleOf:(NSString *)game;
- (void)keep:(DaisyProfile *)profile;                   /* a changed copy of a profile that is not fixed */
- (DaisyProfile *)add:(DaisyProfile *)from named:(NSString *)name;          /* a new one like it. The name gets a number if there is one of it */
- (BOOL)rename:(NSString *)ident to:(NSString *)name;   /* NO for an empty name and for one that cannot be renamed */
- (void)remove:(NSString *)ident;                       /* its games are back at what is recommended, or Global */
/* Global becomes like it. What Global was is kept as a profile, whose name is returned, if there is no other like it. */
- (NSString *)makeGlobal:(NSString *)ident;
@end

/* The recommended start for a game, as the ident of a profile, or nil for Global. program: its EXE. told: what its build says
 * (Info.plist). options: the launch options in use, or nil while they are not known. *why: a sentence for the player. */
NSString *daisy_controls_start(NSString *program, NSString *told, NSString *options, NSString **why);
