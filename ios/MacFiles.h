/* What a Mac game writes into its own folder. That folder is part of the package, which a newer version replaces, so such files
 * live with the game's other saves (in "Game Folder") and have links in their old place. The game sees no difference. */
#import <Foundation/Foundation.h>
extern NSString *const DaisyMacList;                     // at the top of a package: what it came with
void daisy_mac_came(NSURL *package);                     // it was just put in place: writes that list
/* Moves what the game wrote since. Not while it runs. like: a newer version of the package, for one that has no list. */
void daisy_mac_collect(NSURL *package, NSURL *root, NSURL *like);
void daisy_mac_place(NSURL *package, NSURL *root);       // before it runs: links to all that is kept
