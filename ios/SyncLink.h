/* Keeps saves and launch options the same on the devices that a person paired. The Mac app and the one on a device run this same
 * code, and it is the same on both ends of a connection (ios/SaveSync.h decides which saves are later).
 *
 * The one that connects sends the hello of ios/Nearby.h with {"for":"saves"} and gets {"v":1}, if the other's Bonjour record has
 * saves=1. Then each says what it has, and again when that changes:
 *   {"op":"state","games":{game: {"head", "busy": it is open now, "wants": sum of the saves the person chose, "options": {"line","at"}}}}
 * Whoever has the later saves of a game that both have, or the ones the other wants, sends them, with the zip right behind:
 *   {"op":"save","game","head","size","sha256"}
 * and the answer is {"op":"took","game"} or {"op":"no","game","why"}. Nobody sends the saves of a game that was played on both.
 * Of the options the later change wins (at: ms since 1970): one line has nothing to lose, unlike a save. No line: the ones the game was built with. */
#pragma once
#import <Network/Network.h>
#import "SaveSync.h"

extern NSNotificationName const DaisySyncChanged;           /* on the main queue */

@interface DaisySyncGame : NSObject
@property(nonatomic) NSString *ident, *title;
@property(nonatomic) BOOL macGame;
@property(nonatomic) NSURL *root, *manifest;                /* root: nil where the game is not installed and its saves are only kept to pass on */
@property(nonatomic) BOOL busy;                             /* open, or changing: its files are left alone */
@property(nonatomic, copy) BOOL (^open)(void);              /* asked right before its files are touched, on any queue, where it opens outside this app */
@end

typedef NS_ENUM(int, DaisySyncIs) { SyncAlone, SyncSame, SyncSending, SyncWaiting, SyncComing, SyncSplit, SyncFailed };
/* What to show for a game. */
@interface DaisySyncStatus : NSObject
@property(nonatomic) DaisySyncIs is;                        /* waiting: the other has later ones, and they are not on their way yet */
@property(nonatomic) NSString *peer, *name;                 /* the other device, or the last one it was the same with */
@property(nonatomic) NSDictionary *mine, *theirs;           /* heads */
@property(nonatomic) NSDate *last;                          /* when it was last the same on another device */
@property(nonatomic) NSString *problem;
@end

@interface DaisySync : NSObject
@property(class, readonly) DaisySync *shared;
@property(nonatomic, readonly) dispatch_queue_t queue;      /* of its connections: one that joins is on it already */
/* Before anything else. notes: a folder for this. backups: where a game's go. */
- (void)startAs:(NSString *)device called:(NSString *)name notes:(NSURL *)notes backups:(NSURL *(^)(NSString *game))backups;
/* Any queue for all of these. games: all of them, whenever that or a busy one changed. It looks at their files. */
- (void)setGames:(NSArray<DaisySyncGame *> *)games;
- (void)look;
@property(copy) NSDictionary<NSString *, NSDictionary *> *(^options)(void);     /* game -> line, at: those that were ever changed */
@property(copy) void (^takeOptions)(NSString *game, NSString *line, long long at);
/* The paired ones that can be reached now: id -> {"name", "key", "to": nw_endpoint_t}. It connects to these, and again. */
- (void)near:(NSDictionary<NSString *, NSDictionary *> *)peers;
@property(copy) NSSet<NSString *> *off;                     /* peers that the person does not want this with */
- (void)joined:(nw_connection_t)c peer:(NSString *)ident called:(NSString *)name;       /* one came in and said hello */
- (void)forget:(NSString *)peer;                             /* no longer paired */
- (void)leave;                                              /* ends every connection: a game starts */
/* Main queue. */
- (DaisySyncStatus *)statusOf:(NSString *)game;             /* nil: nothing is known of it */
- (NSArray<NSString *> *)linked;                            /* IDs of those it is connected with */
- (void)keepMine:(NSString *)game;                          /* of a game that is split, against every device that has others */
- (void)take:(NSString *)game from:(NSString *)peer;
/* Before the game or the person changes its files. NO while saves are being put there: a moment later it is YES. */
- (BOOL)hold:(NSString *)game;
- (void)free:(NSString *)game;
- (void)cleared:(NSString *)game;                           /* the person deleted its saves */
- (void)use:(NSURL *)backup of:(NSString *)game then:(void (^)(NSError *))then;        /* of one that is only kept */
@end
