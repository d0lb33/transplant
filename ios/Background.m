// Leaving the app and coming back, for every program: runtime/Background.h says who calls this.
//
// iOS refuses GPU work from an app in the background, and a queue that goes on playing there keeps the app awake with a
// loop of its last sounds until iOS cuts it off. A call or another app can cut the sound off as well, and iOS does not
// start it again by itself. So the program stops at its next frame, its sound is paused, and both go on together.
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#include <errno.h>
#include <pthread.h>
#include <stdatomic.h>
#define DAISY_BACKGROUND_PLAIN
#include "../runtime/Background.h"

typedef struct { AudioQueueRef q; int wanted; } output;
static output *outputs; static int count, room;
static pthread_mutex_t table = PTHREAD_MUTEX_INITIALIZER;        // the list; held for a moment only
static pthread_mutex_t sweep = PTHREAD_MUTEX_INITIALIZER;        // no queue goes away while all of them are paused or started
static pthread_mutex_t gate = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t moved = PTHREAD_COND_INITIALIZER;
enum { Gone = 1, Held = 2 };
static _Atomic int away, cut;                                    // why the program waits; cut: the sound was stopped, by us or by iOS
static int waiting;                                              // renderers at the gate
static double lastFrame;
static dispatch_queue_t session;                                 // changing the session can take a while: never on the main thread

/* ---- frames */
// A program that gets no answer for long can take itself for hung and end: Unreal Engine does after 120 seconds. So where
// its threads run on, on a Mac or while the library shows, a frame goes through now and then. iOS suspends an app that is
// away, and refuses its GPU work until then.
#ifndef AWAY_FRAME
#define AWAY_FRAME 10                                            // seconds
#endif
static int runs_on(void) {
#if TARGET_OS_MACCATALYST
    return 1;
#else
    return !(away & Gone);
#endif
}
int daisy_wait_front(void) {
    int waited = 0;
    struct timespec until;
    clock_gettime(CLOCK_REALTIME, &until);
    until.tv_sec += AWAY_FRAME;
    pthread_mutex_lock(&gate);
    while (away) {
        waited = 1; waiting++;
        pthread_cond_broadcast(&moved);
        int late = pthread_cond_timedwait(&moved, &gate, &until) == ETIMEDOUT;
        waiting--;
        if (late && runs_on()) break;
        if (late) {                                              // came back from a long time away, or still there
            clock_gettime(CLOCK_REALTIME, &until);
            until.tv_sec += AWAY_FRAME;
        }
    }
    lastFrame = CACurrentMediaTime();
    pthread_mutex_unlock(&gate);
    return waited;
}
// iOS allows GPU work until this notification has been handled, so a frame that is being made gets a moment to finish.
static void hold(int why) {
    pthread_mutex_lock(&gate);
    away |= why;
    double now = CACurrentMediaTime();
    if (lastFrame && now - lastFrame < 1) {
        struct timespec until;
        clock_gettime(CLOCK_REALTIME, &until);
        until.tv_nsec += 500000000;
        if (until.tv_nsec >= 1000000000) { until.tv_nsec -= 1000000000; until.tv_sec++; }
        while (!waiting && !pthread_cond_timedwait(&moved, &gate, &until)) {}
    }
    pthread_mutex_unlock(&gate);
}
static void let_go(int why) {
    pthread_mutex_lock(&gate);
    away &= ~why;
    if (!away) pthread_cond_broadcast(&moved);
    pthread_mutex_unlock(&gate);
}

/* ---- sound */
static void want(AudioQueueRef q, int wanted) {
    pthread_mutex_lock(&table);
    int i = 0;
    while (i < count && outputs[i].q != q) i++;
    if (i == count) {
        if (count == room) {
            output *more = realloc(outputs, (room + 8) * sizeof *more);
            if (!more) { pthread_mutex_unlock(&table); return; }
            outputs = more; room += 8;
        }
        outputs[count++].q = q;
    }
    outputs[i].wanted = wanted;
    pthread_mutex_unlock(&table);
}
static int wanted(AudioQueueRef q) {
    int is = 0;
    pthread_mutex_lock(&table);
    for (int i = 0; i < count; i++) if (outputs[i].q == q) is = outputs[i].wanted;
    pthread_mutex_unlock(&table);
    return is;
}
static void forget(AudioQueueRef q) {
    pthread_mutex_lock(&table);
    for (int i = 0; i < count; i++) if (outputs[i].q == q) { outputs[i] = outputs[--count]; break; }
    pthread_mutex_unlock(&table);
}
OSStatus daisy_queue_start(AudioQueueRef q) {
    want(q, 1);
    if (away) return 0;                                          // it starts when the app is back
    OSStatus error = AudioQueueStart(q, NULL);
    if (error) cut = 1;
    if (away) AudioQueuePause(q);                                // the app left meanwhile
    return error;
}
OSStatus daisy_queue_pause(AudioQueueRef q) { want(q, 0); return AudioQueuePause(q); }
OSStatus daisy_queue_stop(AudioQueueRef q, Boolean now) { want(q, 0); return AudioQueueStop(q, now); }
OSStatus daisy_queue_dispose(AudioQueueRef q, Boolean now) {
    pthread_mutex_lock(&sweep);
    forget(q);
    pthread_mutex_unlock(&sweep);
    return AudioQueueDispose(q, now);
}
// Pauses or starts every queue the program wants to run. Returns how many; *error is the last one that would not.
static int all(int run, OSStatus *error) {
    int n = 0;
    *error = 0;
    pthread_mutex_lock(&sweep);
    pthread_mutex_lock(&table);
    int total = count;
    AudioQueueRef *list = malloc((total + 1) * sizeof *list);
    for (int i = 0; list && i < total; i++) if (outputs[i].wanted) list[n++] = outputs[i].q;
    pthread_mutex_unlock(&table);
    for (int i = 0; i < n; i++) {
        OSStatus e = run ? AudioQueueStart(list[i], NULL) : AudioQueuePause(list[i]);
        if (e) *error = e;
        if (run && (away || !wanted(list[i]))) AudioQueuePause(list[i]);
    }
    free(list);
    pthread_mutex_unlock(&sweep);
    return n;
}
static void resume(int tries) {
    dispatch_async(session, ^{
        if (away) return;
        NSError *refused = nil;
        OSStatus error;
        [AVAudioSession.sharedInstance setActive:YES error:&refused];
        int n = all(1, &error);
        if (away) return;
        if (!refused && !error) {
            if (atomic_exchange(&cut, 0)) fprintf(stderr, "sound: playing again, %d outputs\n", n);
            return;
        }
        cut = 1;
        if (!tries) { fprintf(stderr, "sound: did not start again: session %ld, output %d\n", (long)refused.code, (int)error); return; }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), session, ^{ if (cut) resume(tries - 1); });
    });
}

void daisy_hold(int on) {
    if (!on) { let_go(Held); resume(6); return; }
    OSStatus error;
    hold(Held);
    cut = 1;
    fprintf(stderr, "sound: paused, the player is in the library, %d outputs\n", all(0, &error));
}

void daisy_background_start(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        session = dispatch_queue_create("daisy.sound.session", DISPATCH_QUEUE_SERIAL);
        AVAudioSession *shared = AVAudioSession.sharedInstance;
        [shared setCategory:AVAudioSessionCategoryPlayback error:nil];
        [shared setActive:YES error:nil];
        NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
        [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
            OSStatus error;
            hold(Gone);
            cut = 1;
            fprintf(stderr, "sound: paused, the app is in the background, %d outputs\n", all(0, &error));
            dispatch_async(session, ^{                           // other apps may play again
                if (away) [AVAudioSession.sharedInstance setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
            });
        }];
        [nc addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil usingBlock:^(NSNotification *n) { let_go(Gone); resume(6); }];
        // iOS does not always say that an interruption is over; being in front again is reason enough to try
        [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification *n) { if (cut) resume(6); }];
        [nc addObserverForName:AVAudioSessionInterruptionNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
            BOOL began = [n.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue] == AVAudioSessionInterruptionTypeBegan;
            fprintf(stderr, "sound: interruption %s\n", began ? "began" : "ended");
            if (began) cut = 1;
            else resume(6);
        }];
        [nc addObserverForName:AVAudioSessionMediaServicesWereResetNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
            fprintf(stderr, "sound: iOS restarted its sound service\n");
            [AVAudioSession.sharedInstance setCategory:AVAudioSessionCategoryPlayback error:nil];
            cut = 1;
            resume(6);
        }];
    });
}
