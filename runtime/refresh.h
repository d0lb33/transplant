#pragma once
/* The screen's refresh rate as a program is told it. 60, so that a program that counts pictures and not time runs at the speed it was made for, unless the
   player asked for more (Frame Rate, ios/PerfMonitor.m). A launcher always gets 60 (ios/GuestLauncher.m). */
#ifdef DAISY_TOUCH_CONTROLLER
#ifdef __cplusplus
extern "C"
#endif
int daisy_refresh(void);
#else
#define daisy_refresh() 60
#endif
