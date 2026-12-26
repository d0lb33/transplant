/* Moves a game's files to another folder or a drive, and back into the app's Documents folder. The game's code, its saves and
 * everything else it wrote stay in the app. Foundation only, so tests/ios/test_game_move.py runs it on the Mac.
 *
 * A game that plays from a zip has that zip moved. One that is unpacked has its large files, those that are as they came, put in
 * a zip at the new place, and then plays from it. The copy is read back from the disk and compared before the game uses it, and
 * the old files go only after that. <root>/.daisy-move.plist says how far a move is, for one that was cut off. */
#pragma once
#import "game_import.h"

/* folder: with access already begun, or nil for Documents. shared: the old zip is another game's too, and stays.
 * *stayed: the old zip, if it could not be removed. Not on the main queue, and not while the game is open. */
BOOL daisy_files_move(NSURL *root, NSURL *manifest, NSString *title, NSURL *folder, BOOL shared, NSString **stayed, DaisyProgress progress, NSError **error);
/* Finishes or undoes one that was cut off, as far as its drives are there. Cheap when there is none. */
void daisy_files_settle(NSURL *root, NSURL *manifest);
/* What a move would take along, or 0. */
unsigned long long daisy_files_movable(NSURL *root, NSURL *manifest);
