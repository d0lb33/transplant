/* The engine of the Transplant app for iPhone and iPad: everything but its small program (ios/Starter.m). It is a library in the
 * app, and a newer one that came later can take its place without a new IPA, signed here like a game (ios/GameSign.h).
 *
 * A .transplantengine is a zip of engine.dylib and an Info.plist (tools/build_library.py engine_package). It comes with a game, or
 * alone, from a paired Mac (ios/Nearby.h), or as a file. What was taken is in Application Support/Engine/Now and runs from the next
 * start on. The app's own engine stays in the app: the starter goes back to it when the newer one does not load or closed twice
 * before it was up. The engine that was made last wins, so a newer app takes the place of an older update.
 *
 * Saves, games and settings are not in the engine, and the same ones are there with either. */
#pragma once
#import <Foundation/Foundation.h>

/* Whether this app has a starter. On a Mac it has none. */
BOOL daisy_engine_can(void);
/* The number of the engine that runs, as a person sees it, and the app's own. */
NSString *daisy_engine_number(void), *daisy_engine_app_number(void);
/* For the other end (ios/Nearby.h): build and made (seconds since 1970) of what runs, starter and shell of the app, and with an
 * update that did not start: failed (when that one was made) and why. */
NSDictionary *daisy_engine_about(void);
/* Why the last update does not run, once for each, or nil. */
NSString *daisy_engine_failure(void);

/* Takes one and signs it. Not on the main queue. sum: of the file, or nil. */
BOOL daisy_engine_take(NSURL *file, NSString *sum, NSError **error);
BOOL daisy_engine_has(NSString *sum);
/* One is ready that runs once the app starts again. */
BOOL daisy_engine_waits(void);

/* Tidies up, and signs the one that is here again if the certificate is another one by now. Not on the main queue. */
void daisy_engine_check(void);
/* This engine is up. Until it said so twice in vain, the starter tries again. */
void daisy_engine_lives(void);
