/* The pages for control profiles (ios/ControlProfiles.h): which one a game uses, the list of them, and one of them. The library
 * and the settings of a game that runs show the same ones, and a controller works in them (ios/PadMenu.h). */
#pragma once
#import <UIKit/UIKit.h>
#import "ControlProfiles.h"

@interface DaisyControlGame : NSObject
@property(nonatomic) NSString *ident, *title, *start, *why;    /* start: the recommended profile's ident, or nil */
@property(nonatomic, readonly) DaisyProfile *used;              /* what it has now */
@end

DaisyControls *daisy_controls(void);                            /* this app's */
DaisyControlGame *daisy_controls_playing(void);                 /* the game of this process; in the library, once one is chosen */
NSString *daisy_controls_of(DaisyControlGame *game);            /* for a row: the profile's name, and whether it is the recommended one */
NSString *daisy_controls_symbol(DaisyProfile *profile);         /* a system symbol that shows what kind it is */
UIViewController *daisy_controls_picker(DaisyControlGame *game);
UIViewController *daisy_controls_list(void);
UIViewController *daisy_controls_switch(NSArray<DaisyProfile *> *profiles, NSString *other, void (^pair)(NSString *ident));    /* which one is a tap away from the one in use; nil: none */
#ifdef DAISY_LIBRARY_HOST
NSArray<DaisyControlGame *> *daisy_library_controls(void);      /* every game that is here (ios/Library.m) */
#endif
