/* The app that holds many games: the library of them, how one gets in, and which one runs (runtime/game_library.h).
 *
 * A package is a zip named <game>.transplant that tools/build_library.py makes. It holds what a build of that game has in
 * its app: Info.plist, resources, and the translated game as game.dylib, which nobody has signed. The app unpacks it, signs
 * the library with the player's certificate (ios/GameSign.h) and loads it when the game is chosen. The touch controls and
 * other settings of the app are shared; launch options, mods, resolution and frame rate are each game's own. All of them are
 * on the game's page, and those a game reads only as it starts are locked there while it runs.
 *
 * The runtime runs one game in a process. While it runs, the player can go back to the library: the game is held as it is
 * when the app is in the background (runtime/Background.h), and Resume lets it go on. To play another one the app has to
 * close, because iOS lets no app start itself again; the other game then opens when the player opens Transplant. */
#pragma once
#import <UIKit/UIKit.h>
#import "NearbyOut.h"
#import "SyncLink.h"

/* Shows the library over the window. chosen: on the main queue, once a game is loaded and the runtime knows it. */
void daisy_library(UIWindow *over, dispatch_block_t chosen);
BOOL daisy_mac_game(void);                          /* the chosen one is a Mac game (macios/kit) */
int daisy_mac_start(UIView *view);                  /* runs it to its end, on the main thread. It answers UIKit itself */
BOOL daisy_library_accepts(NSString *abi);
void daisy_library_started(void);                   /* the chosen game runs from now on */
void daisy_library_pause(UIWindow *over);           /* holds it and shows the library */
void daisy_library_ended(NSString *how);            /* it is over by itself; daisy_library is called next */
void daisy_library_spent(void);                     /* it can not start a second time in this process */
/* Where the chosen game keeps its files and saves. */
NSURL *daisy_library_root(void);
void daisy_library_link(NSURL *url);                /* the app was opened with its own link */

// ---------------------------------------------------------------- between ios/Library.m and ios/LibraryUI.m

typedef NS_ENUM(int, DaisyGameState) { GameReady, GameNeedsFiles, GameDriveAway, GameNeedsUpdate };
@interface DaisyGame : NSObject
@property(nonatomic) NSURL *folder;                 /* its unpacked package; nil for a sample */
@property(nonatomic) NSString *name, *ident, *problem;
@property(nonatomic) BOOL ownName;                  /* the player, here or on the Mac, chose it */
@property(nonatomic) UIImage *cover, *backdrop;     /* two by three with the name on it, and what fills the screen behind it */
@property(nonatomic) BOOL ownCover;                 /* the player chose it */
@property(nonatomic) BOOL ready;                    /* signed with the certificate that is kept now */
@property(nonatomic) BOOL macGame;                /* native arm64, with its own display and input */
@property(nonatomic) BOOL external;                 /* its files come separately */
@property(nonatomic) DaisyGameState state;
@property(nonatomic) NSString *zip, *place;         /* the file it is played from, and the drive that is on, if any */
@property(nonatomic) BOOL moved;                    /* the zip is in a folder that the player had it moved to, not in Documents */
@property(nonatomic) NSDate *played;
@property(nonatomic, readonly) NSURL *root;
@property(nonatomic, readonly) NSUserDefaults *settings;
@property(nonatomic, readonly) BOOL sample;
@end

@class DaisyControlGame;
DaisyControlGame *daisy_game_controls(DaisyGame *game);             /* for its page (ios/ControlsUI.h); nil for a sample */
void daisy_library_learn(void);                                     /* finds out which games have recommended controls; DaisyControlsChanged says so */
NSArray<DaisyGame *> *daisy_games(BOOL samples);                    /* the latest played first */
DaisyGameState daisy_game_state(DaisyGame *game);                   /* looks at its files; not on the main queue */
unsigned long long daisy_game_size(NSURL *folder);                  /* what a folder takes; not on the main queue */
/* What the game takes on this device: itself, its files and saves, and the zip it is played from. A zip on a drive is not in
 * it: that is in *away, or 0 while the drive is gone. Not on the main queue. */
unsigned long long daisy_game_uses(DaisyGame *game, unsigned long long *away, NSString **drive);
NSDictionary *daisy_library_stock(void);                            /* for a Mac that is about to send (DaisyNearby.stock) */
NSArray<NSURL *> *daisy_zips_of(unsigned long long size);           /* those in Documents with exactly this size */
BOOL daisy_game_add(NSURL *package, NSString **ident, NSError **error);
/* Moves a zip of the game's files into Documents and has the game play from it, or unpacks it if the zip cannot be played from.
 * sum: its SHA-256, kept so that the same one is not sent again (daisy_game_has). Not on the main queue. */
BOOL daisy_game_give(DaisyGame *game, NSURL *zip, NSString *name, NSString *sum, void (^news)(unsigned long long done, unsigned long long total), NSError **error);
BOOL daisy_game_has(DaisyGame *game, NSString *sum);
typedef BOOL (^DaisyProgress)(NSString *step, unsigned long long done, unsigned long long total);      /* ios/game_import.h */
/* Installs the game's files from a zip or a folder that the player chose, with access already begun. streaming: the large ones
 * stay in the zip and are read from there. *unpacked: the zip could not be played from, so they are here after all. */
BOOL daisy_game_import(DaisyGame *game, NSURL *from, BOOL streaming, BOOL *unpacked, DaisyProgress progress, NSError **error);
/* Moves the game's files to a folder that the player chose, with access already begun, or into Documents (nil), and has the game
 * play from there (ios/GameMove.h). *stayed: the old zip, if it could not be removed. */
BOOL daisy_game_move(DaisyGame *game, NSURL *folder, NSString **stayed, DaisyProgress progress, NSError **error);
void daisy_game_settle(DaisyGame *game);                            /* finishes a move that was cut off; not on the main queue */
unsigned long long daisy_game_movable(DaisyGame *game);             /* not on the main queue */
/* Before daisy_game_load: opens the zip the game is played from and looks for files that are missing. */
BOOL daisy_game_ready(DaisyGame *game, DaisyProgress progress, NSError **error);
BOOL daisy_files_busy(void);                                        /* the game that waits reads from its zip, and no other can be opened */
/* What a game wrote (ios/Saves.h), and its backups in Documents/Saves, the newest first. Not while the game is open. The one who
 * calls gets no choice about it: before a restore or a removal, what is there now is backed up, and the last three of those stay. */
@interface DaisyBackup : NSObject
@property(nonatomic) NSURL *file;
@property(nonatomic) NSString *ident, *title, *device, *why;
@property(nonatomic) NSDate *made;
@property(nonatomic) unsigned long long size;
@end
DaisyBackup *daisy_backup_of(NSURL *zip);           /* nil if it is no backup */
NSArray<DaisyBackup *> *daisy_backups(NSString *ident);
NSURL *daisy_backups_folder(void);
NSURL *daisy_saves_keep(DaisyGame *game, DaisyProgress progress, NSError **error);
BOOL daisy_saves_restore(DaisyGame *game, NSURL *zip, DaisyProgress progress, NSError **error);
/* left: files that came with the game and that it changed, which stay because the zip they came from is not at hand. */
BOOL daisy_saves_delete(DaisyGame *game, NSUInteger *left, DaisyProgress progress, NSError **error);
NSArray<DaisySyncGame *> *daisy_sync_games(void);                    /* not on the main queue */
NSDictionary<NSString *, NSDictionary *> *daisy_options_all(void);  /* DaisySync.options */
void daisy_options_take(NSString *ident, NSString *line, long long at);
/* To send the game. lacks: what it has to say if the files cannot go along. Not on the main queue. */
NSArray<DaisyParcel *> *daisy_game_parcels(DaisyGame *game, NSString **lacks);
BOOL daisy_game_load(DaisyGame *game, NSError **error);             /* not on the main queue: signing takes time */
void daisy_game_remove(DaisyGame *game);                            /* the package; files and saves stay */
BOOL daisy_game_set_cover(DaisyGame *game, UIImage *cover);         /* nil: the package's own again */
/* Covers, for a Mac to have the same (DaisyNearby.covers). When each was chosen, in ms since 1970; less than 0: taken away then. */
NSDictionary<NSString *, NSNumber *> *daisy_covers(void);
NSData *daisy_cover_data(NSString *ident);
BOOL daisy_cover_take(NSString *ident, NSData *data, long long at); /* the Mac's, or none without data */
/* What the player calls a game. Its package, its folder and its saves keep the name they were made with. An empty name is the
 * package's own again. Kept the same on a Mac as covers are: {game: {"name", "at"}}, only of games that are here and were renamed. */
void daisy_game_rename(DaisyGame *game, NSString *name);
NSDictionary<NSString *, NSDictionary *> *daisy_names(void);
BOOL daisy_name_take(NSString *ident, NSString *name, long long at);
UIImage *daisy_drawn_cover(NSString *name, BOOL lettered);          /* for a game without art */
NSString *daisy_running(void);                                      /* the game this process belongs to, or nil */
BOOL daisy_running_ended(void);
BOOL daisy_running_spent(void);
void daisy_library_begin(void), daisy_library_over(void);
