/* A trackpad, mouse buttons and single keyboard keys on the screen, for games that want a mouse and keyboard (ios/TouchDeck.m).
 * The touch pad (ios/TouchController.m) owns one of these, puts it under the settings button, and keeps what it holds in a
 * control profile (ios/ControlProfiles.h). The deck knows nothing of profiles, and the touch pad nothing of what is on the deck. */
#pragma once
#import <UIKit/UIKit.h>

@interface DaisyDeck : UIView
/* What is on the deck, as property list values only, or nil for nothing. Places are parts of the safe area, for a wide and a
 * narrow screen, as in a touch layout; a preset's are so many key widths from the edges, until they are moved. Unknown or damaged entries are left out, never trusted. */
@property(nonatomic, copy) NSDictionary *layout;
/* The player changed it while editing. Main thread. */
@property(nonatomic, copy) void (^changed)(void);
@property(nonatomic) CGRect safe;                       /* where controls may be, in the deck's own coordinates */
@property(nonatomic) CGFloat opacity;                   /* of controls that are not pressed */
@property(nonatomic) BOOL haptics;
@property(nonatomic) BOOL editing;                      /* controls can be dragged, resized, set up and removed; the game gets nothing */
@property(nonatomic, readonly) BOOL empty;
@property(nonatomic, readonly) BOOL held;               /* a finger is on a control, or a key that stays down is down */
/* While editing, one control can be chosen. tools has its name, size and options, 272 points wide and as high as its frame says,
 * for the touch pad to show in its bar; nil while none is chosen. chose: tools is another one now. Main thread. */
@property(nonatomic, readonly) UIView *tools;
@property(nonatomic, copy) void (^chose)(void);
- (void)unchoose;                                       /* something that is not on the deck was chosen */
@property(nonatomic) CGRect avoid;                      /* the bar's frame: a control that is added does not go under it */
- (void)addFrom:(UIViewController *)over;               /* the list of what can be added, over that controller, while editing */
/* What else can be added from that list: the touch pad's own pieces. The deck knows only their names. */
@property(nonatomic, copy) NSArray<NSString *> *pieces;                 /* nil: none */
@property(nonatomic, copy) BOOL (^hasPiece)(NSInteger piece);
@property(nonatomic, copy) void (^flipPiece)(NSInteger piece);          /* adds it, or takes it off */
@property(nonatomic, copy) NSArray<NSValue *> *(^solid)(void);          /* each button of the gamepad, without its corners */
@property(nonatomic, copy) NSArray<NSValue *> *(^taken)(void);          /* where those are now: what is added goes beside them */
- (BOOL)clear:(CGRect)rect;                                              /* no control of the deck is there */
- (void)giveWay;                                                        /* after a layout: what was arranged on another screen moves off what is taken on this one */
- (CGPoint)roomFor:(CGSize)size near:(CGPoint)want;                     /* the center of the nearest free place, or want if there is none */
- (int)mode;                          // the game's pointer: 0 it shows none, 1 it shows it, 2 it holds it
- (CGFloat)gapAt:(CGPoint)point;                                        /* how far that is from the control that would take it. 0: on it; large: none would */
- (void)releaseAll;                                     /* lets go of every key and button: a menu opened, the app went away */
/* hitTest: gives nil where there is no control, so those touches go on to the game or the touch pad. */

/* Decks to start from, by a name that never changes: "mouse" has the trackpad with its buttons, "wasd" adds movement keys.
 * "both" is a few keys for the free places around a gamepad. */
+ (NSArray<NSString *> *)presets;
+ (NSString *)titleOf:(NSString *)preset;
+ (NSDictionary *)preset:(NSString *)name;
+ (BOOL)hasPad:(NSString *)preset;                      /* the gamepad belongs to it */
@end
