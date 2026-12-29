#pragma once
/* The window of a game in a Mac Catalyst app (ios/MacWindow.m). A game's full screen is the Mac's own full screen, with a space of its own, and a game
   in a window is in a window. The game says which when it changes its setting; the green button and Control-Command-F go on working, and what was
   chosen with them stands until the game's setting changes. macOS itself keeps the window's place and size. */
#include <TargetConditionals.h>
#if TARGET_OS_MACCATALYST
#include "MacAsks.h"
#ifdef __OBJC__
#import <UIKit/UIKit.h>
void daisy_mac_window(UIWindowScene *scene);     /* main thread, before the game starts */
#endif
void daisy_mac_asks(int full);                   /* any thread, with every frame: what the game's own setting is */
int daisy_mac_whole(double *w, double *h);       /* any thread: the part of the display that a game has in full screen, below the notch. 0: not known */
#endif
