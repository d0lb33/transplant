// Leaving an app and coming back (ios/Background.m), as a Mac Catalyst tool. The queues are real and play silence.
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#include <pthread.h>
#include <stdatomic.h>
#include <unistd.h>
#include "../../runtime/Background.h"

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "background.m:%d: %s\n", __LINE__, #x); exit(1); } } while (0)
typedef struct { AudioQueueRef q; _Atomic int asked; } sound;
static void more(void *user, AudioQueueRef q, AudioQueueBufferRef b) {
    ((sound *)user)->asked++;
    AudioQueueEnqueueBuffer(q, b, 0, NULL);
}
static void make(sound *s) {
    AudioStreamBasicDescription d = {48000, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, 8, 1, 8, 2, 32, 0};
    CHECK(!AudioQueueNewOutput(&d, more, s, NULL, NULL, 0, &s->q));
    for (int i = 0; i < 3; i++) {
        AudioQueueBufferRef b;
        CHECK(!AudioQueueAllocateBuffer(s->q, 480 * 8, &b));
        memset(b->mAudioData, 0, b->mAudioDataByteSize = 480 * 8);
        AudioQueueEnqueueBuffer(s->q, b, 0, NULL);
    }
}
static int plays(sound *s) { int before = s->asked; usleep(300000); return s->asked - before > 5; }
static void post(NSString *name, NSDictionary *info) { [NSNotificationCenter.defaultCenter postNotificationName:name object:nil userInfo:info]; usleep(400000); }

static _Atomic int frames, waits, stop;
static void *render(void *unused) {
    while (!stop) { waits += daisy_wait_front(); frames++; usleep(5000); }
    return NULL;
}
static int draws(void) { int before = frames; usleep(200000); return frames - before > 5; }

int main(void) { @autoreleasepool {
    static sound playing, paused, late, ended;
    pthread_t t;
    daisy_background_start();
    make(&playing); make(&paused); make(&late); make(&ended);
    if (AudioQueueStart(playing.q, NULL) || !plays(&playing)) { puts("no sound output here: skipped"); return 0; }
    CHECK(!AudioQueueStart(paused.q, NULL) && !AudioQueuePause(paused.q));
    CHECK(!AudioQueueStart(ended.q, NULL) && plays(&ended));
    pthread_create(&t, NULL, render, NULL);
    CHECK(draws());

    double left = CACurrentMediaTime();
    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    CHECK(CACurrentMediaTime() - left < .4);                     // the frame in progress ended; nothing ran into the time limit
    usleep(200000);
    CHECK(!plays(&playing) && !plays(&ended) && !draws());
    CHECK(!AudioQueueStart(late.q, NULL) && !plays(&late));      // started while away: heard on return
    CHECK(!AudioQueueDispose(ended.q, true));                    // ended while away: gone
    int was = frames;                                            // away for long: a frame now and then, so that no program takes itself for hung
    usleep(5000000);
    CHECK(frames - was >= 2 && frames - was <= 3 && !plays(&playing));
    int seen = waits;
    post(UIApplicationWillEnterForegroundNotification, nil);
    CHECK(plays(&playing) && plays(&late) && !plays(&paused) && draws() && waits == seen + 1);
    usleep(2500000);
    CHECK(waits == seen + 1);                                    // in front nothing waits
    daisy_hold(1); was = frames; usleep(2500000); CHECK(frames - was == 1 || frames - was == 2); daisy_hold(0); usleep(400000); CHECK(draws());   // the same behind the library

    // iOS takes the sound away and gives it back
    post(AVAudioSessionInterruptionNotification, @{AVAudioSessionInterruptionTypeKey: @(AVAudioSessionInterruptionTypeBegan)});
    CHECK(draws());
    CHECK(!(AudioQueuePause)(playing.q) && !plays(&playing));    // as iOS does it: the program did not ask for it
    post(AVAudioSessionInterruptionNotification, @{AVAudioSessionInterruptionTypeKey: @(AVAudioSessionInterruptionTypeEnded)});
    CHECK(plays(&playing) && !plays(&paused));
    // the same, but only the app coming to the front says that it is over
    post(AVAudioSessionInterruptionNotification, @{AVAudioSessionInterruptionTypeKey: @(AVAudioSessionInterruptionTypeBegan)});
    (AudioQueuePause)(playing.q);
    post(UIApplicationDidBecomeActiveNotification, nil);
    CHECK(plays(&playing));

    stop = 1; pthread_join(t, NULL);
    usleep(1100000);
    left = CACurrentMediaTime();
    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    CHECK(CACurrentMediaTime() - left < .3);                     // nobody draws: nothing to wait for
    post(UIApplicationWillEnterForegroundNotification, nil);
    for (int i = 0; i < 5; i++) {                                // out and in quickly
        [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
        [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationWillEnterForegroundNotification object:nil];
    }
    usleep(500000);
    CHECK(plays(&playing) && plays(&late) && !plays(&paused));
    puts("background: ok");
} return 0; }
