/* What a game wrote, as a zip: its saves and settings (ios/Saves.m). No rules for single games: everything in the game's Windows
 * folders that did not come with it, or that it changed. Programs (.exe, .dll) are left out, both ways, and so are
 * the pipelines this device met and what is in Windows's TEMP: they are no saves, and another device has its own.
 *
 * The first entry is "Transplant Save.json", stored: {"format":1,"game":bundle ID,"title","made":seconds since 1970,"device","why",
 * "files":{path:[size, seconds]}}. Only the files it names are ever written. Paths are from the game's folder:
 * data/… beside the program, drive_c/… and registry.txt for a 32-bit game, data/AppData/… and data/.daisy-registry for a 64-bit one. */
#pragma once
#import "game_import.h"

/* A game's folder, and the list of the files that came with it, or nil if they are in the package. */
@interface DaisySaves : NSObject
- (instancetype)initWithRoot:(NSURL *)root manifest:(NSURL *)manifest game:(NSString *)ident title:(NSString *)title;
@property(nonatomic) BOOL macGame;                          /* saves in folders that begin with a dot, as on Unix, are its own */
/* path -> [size, seconds]. */
- (NSDictionary<NSString *, NSArray *> *)files;
- (NSString *)at:(NSString *)path;                          /* where one of them is */
/* A new zip in folder. why: nil if the person asked for it. nil with *error, also when there is nothing to keep. */
- (NSURL *)backUpInto:(NSURL *)folder device:(NSString *)device why:(NSString *)why progress:(DaisyProgress)progress error:(NSError **)error;
/* Puts a backup in place of what the game wrote. All of it is unpacked and checked before anything is touched. */
- (BOOL)restore:(NSURL *)zip error:(NSError **)error;
/* Takes away what the game wrote. originals: also files that came with the game and that it changed; the caller puts them back. */
- (BOOL)removeWithOriginals:(BOOL)originals error:(NSError **)error;
@end

/* A folder as a zip, for a game that goes to another device. The same folder makes the same bytes, so that a transfer goes on. */
BOOL daisy_zip_folder(NSURL *folder, NSURL *zip, NSSet<NSString *> *without, BOOL (^more)(unsigned long long done), NSError **error);

/* What a zip says it is, without unpacking it, or nil if it is no backup. */
NSDictionary *daisy_save_info(NSURL *zip);
