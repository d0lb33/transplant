#pragma once
/* Where a game's windows are in the app's view: all of it, but below the title bar of a window on a Mac. A Mac Catalyst window's content is under its
   title bar too, and says how much with its safe area. In full screen that is nothing. An iPhone or iPad game goes under the notch. Main thread. */
#import <UIKit/UIKit.h>
static inline CGRect daisy_game_area(UIView *v) {
#if TARGET_OS_MACCATALYST
    return UIEdgeInsetsInsetRect(v.bounds, UIEdgeInsetsMake(v.safeAreaInsets.top, 0, 0, 0));
#else
    return v.bounds;
#endif
}
/* puts the view of the game's windows there. What is under the title bar has a window's color: its name could not be read on black */
static inline void daisy_place_game(UIView *root, UIView *game) {
    game.frame = daisy_game_area(root);
#if TARGET_OS_MACCATALYST
    enum { STRIP = 0x7469746c }; UIView *strip = [root viewWithTag:STRIP];
    if (!strip) { strip = [UIView new]; strip.tag = STRIP; strip.backgroundColor = UIColor.systemBackgroundColor; [root insertSubview:strip atIndex:0]; }
    strip.frame = CGRectMake(0, 0, root.bounds.size.width, root.safeAreaInsets.top);
#endif
}
/* what is beside the game's windows is not touched: the app's own label and button are under this */
@interface DaisyGameArea : UIView @end
