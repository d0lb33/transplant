/* Game files for apps built with --external-data (ios/game_import.m). The bundle holds GameFiles.plist, a list of paths,
 * sizes and SHA-256 hashes. The files themselves come from a zip or folder and stay in <root>/data across app updates. */
#pragma once
#import <Foundation/Foundation.h>

/* Bytes done of total for the current step. Return NO to cancel. Called on the working thread. */
typedef BOOL (^DaisyProgress)(NSString *step, unsigned long long done, unsigned long long total);

/* Files above this size can stay in the zip when they are stored there, as they are or in blocks (ios/zip_blocks.h).
 * tools/game_data.py stores the same ones. */
enum { DAISY_STREAM_ABOVE = 1 << 20 };

/* Unpacks a game package (ios/Library.h) into folder, which the caller made and removes after a failure. Every entry is
 * checked as a mod's is, and keeps its name as it is written. */
BOOL daisy_unpack_game(int zip, NSURL *folder, NSError **error);
/* Whether such a zip can have this path. */
BOOL daisy_zip_name(NSString *path);

@interface DaisyGameFiles : NSObject
/* nil when the manifest is missing or unreadable. */
- (instancetype)initWithManifest:(NSURL *)manifest root:(NSURL *)root;
@property(nonatomic, readonly) NSUInteger fileCount;
@property(nonatomic, readonly) unsigned long long totalBytes;

/* Large files stay in the zip and are read from there (ios/zip_stream.m), so the game exists once. Set it before the calls
 * below. A game installed this way needs mount: before each launch, and missing: counts those files as missing without it. */
@property(nonatomic) BOOL streaming;
/* Opens the zip for reading while the game runs. NO with *error when it is not this game's. */
- (BOOL)mount:(NSURL *)zip error:(NSError **)error;
- (void)unmount;
/* The mounted zip again, after its drive was away. NO for any other file. */
- (BOOL)reconnect:(NSURL *)zip;
/* What the mounted zip keeps to itself. */
@property(nonatomic, readonly) unsigned long long streamedBytes;
/* Entries of the manifest whose files could be in a zip instead: large, not code, and as they were installed. */
@property(nonatomic, readonly) NSArray<NSDictionary *> *movable;
/* Whether any installed file is only a placeholder. */
- (BOOL)usesZip;

/* Paths not yet installed in the version this app needs, or nil with *error. Files an earlier build left in data/ are
 * hashed once and adopted. A file the program has changed since it was installed counts as installed. */
- (NSArray<NSString *> *)missing:(DaisyProgress)progress error:(NSError **)error;

/* Installs whatever is missing from a zip or folder. An extra top folder, other files and a zip holding only the missing
 * files are all fine. Only paths in the manifest are ever written, and only after their hash matches. When
 * streaming, files that can stay in the zip are matched by size, and by hash if they are in blocks, and installed copies the program has not changed
 * give up their space. Returns NO with
 * *error when files are still missing afterwards; the good ones are kept, so another attempt continues from there. */
- (BOOL)importFrom:(NSURL *)source progress:(DaisyProgress)progress error:(NSError **)error;
@end
