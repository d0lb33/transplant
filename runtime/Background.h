#pragma once
// Leaving an iOS app and coming back (ios/Background.m), for every program and both runtimes. A renderer waits in
// daisy_wait_front before it presents. A sound output needs nothing: the names below stand for the Audio Queue calls, so
// each queue is paused while the app is away and started again when it is back, if the program still wants it to run.
#ifdef DAISY_TOUCH_CONTROLLER
#include <AudioToolbox/AudioToolbox.h>
#ifdef __cplusplus
extern "C" {
#endif
void daisy_background_start(void);               // once, at launch: the sound session and the notifications
int daisy_wait_front(void);                      // waits while the app is in the background or held, but not for ever where the app runs on; 1 if it had to
void daisy_hold(int on);                         // the same stop while the app is in front, for the library of games; main thread
OSStatus daisy_queue_start(AudioQueueRef q);
OSStatus daisy_queue_pause(AudioQueueRef q);
OSStatus daisy_queue_stop(AudioQueueRef q, Boolean now);
OSStatus daisy_queue_dispose(AudioQueueRef q, Boolean now);
#ifdef __cplusplus
}
#endif
#ifndef DAISY_BACKGROUND_PLAIN
#define AudioQueueStart(q, at) daisy_queue_start(q)
#define AudioQueuePause(q) daisy_queue_pause(q)
#define AudioQueueStop(q, now) daisy_queue_stop(q, now)
#define AudioQueueDispose(q, now) daisy_queue_dispose(q, now)
#endif
#endif
