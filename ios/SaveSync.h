/* One device's copy of a game's saves, and whether it or another device's is the later one. Shared by the app on a device and the
 * one on a Mac (app/transplant), so that both decide the same way. Foundation only. tests/ios/test_save_sync.py
 *
 * What a copy is, its head, is a JSON object: {"v":{device: n}, "sum", "files", "bytes", "at", "on", "past"}. Every device counts
 * the times it changed the saves, and v has the counts that went into this copy: what it was played on from. past has, in the same
 * way, copies that a person passed over for this one, or deleted. A copy is later than another only if all of the other's counts are in
 * its v or past, and not the other way round. If each has one that the other lacks, both were played on, and only the person can say
 * which goes on: no clock is asked, because clocks of devices differ and the later save is not always the wanted one.
 * sum: SHA-256 of the names and contents, "" if there are none. at: when the game last wrote one, in seconds since 1970. on: the
 * device where that was.
 *
 * Nothing goes without a copy: before another device's saves are put in place, those that are here become a backup. */
#pragma once
#import "Saves.h"

typedef NS_ENUM(int, DaisySaveIs) { SavesSame, SavesOurs, SavesTheirs, SavesSplit };        /* same; ours or theirs is later; both were played on */
DaisySaveIs daisy_saves_compare(NSDictionary *mine, NSDictionary *theirs);
BOOL daisy_saves_head(id head);                             /* whether what another device sent is one */

static NSString *const daisyBeforeSync = @"Before syncing", *const daisyNotChosen = @"Not chosen";     /* why, of a backup. The second kind is never cleaned up */

@interface DaisySaveCopy : NSObject
/* notes: a folder of this game's own. device: its ID, and what people call it. backups: where those go. */
- (instancetype)initWithNotes:(NSURL *)notes game:(NSString *)ident title:(NSString *)title device:(NSString *)device called:(NSString *)name backups:(NSURL *)backups;
/* Where the game keeps them. nil: it is not installed here, and this copy is only kept to pass on. */
@property(nonatomic) DaisySaves *saves;
@property(nonatomic, readonly) NSDictionary *head;          /* as it was last looked at */
/* Not while the game runs, and not on the main queue: these read files. */
- (NSDictionary *)look;                                     /* the head now; counts one more if the game wrote something */
- (NSURL *)pack:(NSError **)error;                          /* what head says as a zip, until packed: is called */
- (void)packed;
/* Another device's copy in place of this one. Refused if that would cost something that is only here, unless the person chose it. */
- (BOOL)take:(NSURL *)zip head:(NSDictionary *)theirs chosen:(BOOL)chosen error:(NSError **)error;
- (void)merge:(NSDictionary *)theirs;                       /* they have the same saves: from now on both know it */
- (void)keepOver:(NSDictionary *)theirs;                    /* the person chose this one */
- (void)cleared;                                            /* the person deleted the saves here. Older ones do not come back by themselves */
- (BOOL)use:(NSURL *)backup error:(NSError **)error;        /* a backup goes on, as the latest */
@end
