#pragma once
#include "../w64/xpad_state.h"

@class UIWindow, UIViewController, UIPress;
void daisy_touch_install(UIWindow *window);
void daisy_touch_settings(UIViewController *over);    // the settings sheet, before a game runs
NSSet<UIPress *> *daisy_touch_command(NSSet<UIPress *> *presses);   // Command+V types what was copied; A, C, X and Z go as Ctrl's. The presses that are left
int daisy_screen_lines(void);   // the pixels of the screen's short side, the most that Resolution can be. Main thread
NSArray<NSString *> *daisy_line_names(NSArray<NSNumber *> **values, NSUserDefaults *settings, NSInteger *chosen);     // what the Resolution menu offers here, and which one is set
int daisy_covered(void);        // the settings sheet or the keyboard is up; DaisyCovered is posted when that changes
uint32_t daisy_touch_poll(xpad physical, uint32_t *packet, xpad *out);
