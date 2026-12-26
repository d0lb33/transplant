#pragma once
#import <UIKit/UIKit.h>

/* The screen before the game, in a window over it. It gets the game's files if the app does not carry them (a zip or
 * folder), connects the zip a game is played from, and calls start on the main queue when the player starts the game. */
void daisy_launch(UIViewController *host, NSURL *root, dispatch_block_t start);
/* Where there are several games, the way back to them from the settings sheet of the one that runs. NULL otherwise. */
extern void (^daisy_launch_home)(void);
extern NSString *daisy_launch_name;                  /* what the player calls the game that runs, in the library; else nil */
#ifdef DAISY_LIBRARY_HOST
/* There, no screen comes before the game: the library has its files ready (daisy_game_ready) and says where they are. */
@class DaisyGameFiles, DaisyGameSource;
void daisy_play_from(DaisyGameFiles *files, DaisyGameSource *source);
BOOL daisy_plays_from_zip(void);                          /* the game of this process has a zip open */
#endif

/* What the library looks like too. */
UIColor *daisy_field(UIImage *cover, UIColor **ink);      /* the cover's strongest colour, and black or white for the text on it */
UIColor *daisy_darker(UIColor *c, CGFloat by);
UIImage *daisy_mark(CGFloat side, UIColor *ink);
/* The bundle lists its game files instead of carrying them. */
BOOL daisy_external_data(void);
