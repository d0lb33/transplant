/* Fades and moves of the controls over a game, without an animation of iOS (ios/TouchDeck.m).
 * While Core Animation runs one, an iPhone shows a game's pictures at another beat: at 30 fps every picture then stays 41.7 ms
 * instead of 33.3, although it was ready long before. A control that is only set again, as a stick under a finger is, does not
 * do that. So these set it again, at the game's own rate. */
#pragma once
#import <UIKit/UIKit.h>

/* changes sets the alpha, center or transform of some of these views, which then get there within that time. What is set
 * from elsewhere meanwhile wins. A view that is on its way there already goes on. done: nil, or called at the end. Main thread. */
void daisy_ease(NSArray<UIView *> *views, double seconds, double delay, void (^changes)(void), void (^done)(void));
void daisy_ease_stop(UIView *view);                     /* it stays as it is now */
