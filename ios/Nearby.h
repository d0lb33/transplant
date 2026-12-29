/* Paired devices: a Mac with the Transplant app (app/transplant/Nearby.swift is that end), and other iPhones and iPads. They send games
 * and new versions of this app over the air, and keep covers, names, launch options and saves (ios/SyncLink.h) the same.
 *
 * An iPhone or iPad waits for the others, and looks for them as a Mac does (ios/NearbyOut.h). What is said here of a Mac goes for one
 * of those as well: it is the side that connects. Two of them do not both connect to keep things the same, only the one with the lower ID.
 *
 * This device offers itself with Bonjour on the local network and, without one, straight to the other: Apple's peer-to-peer
 * Wi-Fi, which needs Wi-Fi to be on but no network. A device is paired once. Both make a key together (ECDH on P-256) and show six digits taken from it, and the person
 * says on both that they are the same. The Mac binds itself to its half before it sees this one's, so somebody between the
 * two has one try in a million. After that every connection is TLS with the key they share, and no other Mac gets in.
 *
 *   _transplant-pair._tcp   only while the person has the pairing screen open. Plain, and carries nothing but the pairing
 *   _transplant._tcp        for paired Macs, while the library is open
 *
 * A device says in its hello which kinds it takes: "game" (a package), "files" (a zip of a game's files), "app" (an IPA of
 * Transplant, which is only kept: the person installs it with a tool of their own) and "engine" (ios/Engine.h). The Mac says in its
 * hello whether it is trying again by itself, and with a put the title to show and which one of how many it is.
 *
 * A device whose app has a starter also says what it runs, there and in the answers below: "build", the number a person sees;
 * "made", when that engine was made, in seconds since 1970; "starter" and "shell", what the app around it is. The Mac sends its
 * engine before the games when it was made later. The device takes it, answers, and starts again by itself once nothing is
 * open there and nothing else comes in: "holds" says why not yet. After that its "made" is the new one. "failed" is the "made"
 * of an engine that did not start, so that the Mac does not send it again and again, and "why" the reason.
 *
 * A hello with {"for":"watch"} is for a connection of its own that sends no files. The device says its version, and with the
 * person's leave (logs) it sends its log as it grows, also while a game runs: {"run", "at", "bytes"}. The Mac says what it
 * has, so nothing is lost with a connection, and what a run wrote before it crashed comes when Transplant opens again.
 *
 * A device whose hello says {"pieces":1} takes the SHA-256 of every piece of a file with its put ("piece": bytes, "pieces": the
 * sums one after another, in base64). It checks each piece as it comes and writes down on the disk how many are good, so a crash,
 * a lost connection or a pause costs one piece at most, also in a file of 40 GB, and nothing is read again at the end.
 * {"paused":true} in place of its hello: the person paused it there. The hello comes when they go on. An error with
 * {"later":true} is no reason to give up: a game is being played, or another file is being taken in. {"op":"pause"} and
 * {"op":"stop"} from the Mac, in a connection of their own, say why nothing comes.
 *
 * A hello with {"for":"about"} asks what this device has: its free space and size, and with stock what each game takes. It
 * is answered and over. A put says how much the file needs in all ("room"), so one that will not fit is refused before it comes.
 *
 * A device whose Bonjour record has covers=1 takes a hello with {"for":"covers"}. That connection stays open while the library is,
 * so that a cover chosen on one side is on the other at once. Each says what it has, {"op":"covers","games":{game: at}}, when it
 * begins and when that changes: at is when the cover was chosen, in ms since 1970, less than 0 if it was taken away then, and 0
 * if there never was one. Whoever has the later one of a game that the other has too sends it: {"op":"cover","game","at","size"}
 * and then size bytes of a picture. The Mac answers for its games only, so a device gets no covers of others.
 * What a person calls a game goes along in the first message, "names":{game: {"name","at"}}, with those that were ever changed.
 * The later one wins there too. An empty name is the game's first one again. A side that does not know names leaves them out.
 *
 * A message is its length (4 bytes, big-endian) and a JSON object. After {"op":"put"} and the answer {"have":n} come the
 * file's bytes from n on, so a transfer that was cut off goes on where it stopped. A file is used only if its sums are right.
 * One that is here in full but could not be taken in is kept as well. */
#pragma once
#import <Foundation/Foundation.h>
#import "NearbyOut.h"

extern NSNotificationName const DaisyNearbyChanged;         /* posted on the main queue */

@interface DaisyNearby : NSObject
@property(class, readonly) DaisyNearby *shared;
/* All of these are for the main queue. */
@property(nonatomic) NSString *name, *model;                /* of this device, as the Mac shows it */
@property(nonatomic, readonly) NSString *ident;             /* of this device, for those it is paired with */
@property(nonatomic, readonly) NSArray<NSDictionary *> *macs;      /* id, name and model of the paired ones; model is "Mac" for a Mac */
- (void)forget:(NSString *)mac;
@property(nonatomic) BOOL pairing;                          /* new ones can see this device, and it looks for them */
@property(nonatomic, readonly) NSArray<NSDictionary *> *strangers;     /* id and name of devices that wait to be paired */
- (void)pairWith:(NSString *)stranger;                      /* asks as if the other had begun */
@property(nonatomic, readonly) BOOL meeting;                /* that is going on */
@property(nonatomic, readonly) NSArray<NSString *> *nearby; /* IDs of paired iPhones and iPads with their library open */
@property(nonatomic) BOOL syncs;                            /* DaisySync is set up. Before open */
@property(nonatomic, readonly) DaisySending *out;           /* what this device sends, or sent last until clearOut */
- (void)send:(NSArray<DaisyParcel *> *)parcels title:(NSString *)title to:(NSString *)peer;
- (void)clearOut;
#ifdef DAISY_NEARBY_TEST
- (void)pretend:(NSString *)ident port:(NSString *)port to:(BOOL)pair;
#endif
@property(nonatomic) BOOL open;                             /* paired Macs can send */
@property(nonatomic) BOOL logs;                             /* paired Macs can read the log, also while a game runs */
@property(nonatomic) NSURL *logFolder;                      /* with Current.log and Previous.log */
@property(nonatomic, readonly) BOOL watched;                /* one of them reads it now */
/* Shows the number and calls answer once. withdrawn: the Mac gave up before that. */
@property(nonatomic, copy) void (^ask)(NSString *mac, NSString *number, void (^answer)(BOOL same));
@property(nonatomic, copy) void (^withdrawn)(void);
/* More for the Mac to know about this device: a JSON object. */
@property(nonatomic, copy) NSDictionary *(^about)(void);
/* What the Mac needs to say how much is free after a file came: a JSON object. Not on the main queue. */
@property(nonatomic, copy) NSDictionary *(^stock)(void);
/* Not on the main queue. why: a reason to refuse a file before it is sent, or nil. take: the whole file, checked; it may move
 * it. already: this device has it. what: kind ("game", "files", "app" or "engine"), name, title, game (its bundle ID), size, sha256, abi, part, of. */
@property(nonatomic, copy) NSString *(^refuse)(NSDictionary *what);
@property(nonatomic, copy) BOOL (^already)(NSDictionary *what);
@property(nonatomic, copy) NSError *(^take)(NSDictionary *what, NSURL *file, void (^news)(unsigned long long done, unsigned long long total));
/* Covers of the games that are here, by bundle ID. Not on the main queue. takeCover: NO if this one is as new, or it is no picture;
 * without data the cover goes. coversChanged, on any queue: look again. It costs nothing if nothing changed. */
@property(nonatomic, copy) NSDictionary<NSString *, NSNumber *> *(^covers)(void);
@property(nonatomic, copy) NSData *(^cover)(NSString *game);
@property(nonatomic, copy) BOOL (^takeCover)(NSString *game, NSData *data, long long at);
/* Names, the same way (coversChanged tells of them too). takeName: NO if the one here is as new. Without these two, none. */
@property(nonatomic, copy) NSDictionary<NSString *, NSDictionary *> *(^names)(void);
@property(nonatomic, copy) BOOL (^takeName)(NSString *game, NSString *name, long long at);
- (void)coversChanged;
/* Files elsewhere on this device that may be the same one. They are read to check that before one is taken. */
@property(nonatomic, copy) NSArray<NSURL *> *(^find)(NSDictionary *what);

@property(nonatomic, readonly) NSString *from, *what, *step; /* the Mac, the file and what happens to it; what is nil at rest */
@property(nonatomic, readonly) unsigned long long done, total;
@property(nonatomic, readonly) double left;                 /* seconds until all of it is here, or 0: not known yet */
@property(nonatomic, readonly) BOOL coming;                 /* something of it is read, checked or added right now. No between two files */
@property(nonatomic, readonly) NSString *last;              /* the last file that was taken in */
@property(nonatomic, readonly) NSString *problem;           /* why the last one was not, or why nothing can be found */
@property(nonatomic, readonly) BOOL unseen;                 /* that is it: iOS lets no device find this one */
@property(nonatomic, readonly) NSDictionary *item;          /* the file that comes in, or the last one until clear */
@property(nonatomic, readonly) NSString *held;              /* why item does not come in right now, though more of it will */
@property(nonatomic, readonly) BOOL paused;                 /* by the person here */
- (void)pause;
- (void)resume;
- (void)recall;                                             /* what was coming in when the app was last open */
- (void)discard;                                            /* the held one, and what is here of it */
- (void)clear;                                              /* the person has seen what became of it */
- (void)listen;                                             /* again, after iOS closed it in the background */
- (void)stop;                                               /* what is here already is kept, and goes on when it is sent again */
@end
