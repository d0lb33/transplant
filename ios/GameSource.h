/* Where the game zip is: in the app's Documents folder, elsewhere on the device, or on a drive. Kept across launches. */
#pragma once
#import <Foundation/Foundation.h>

@interface DaisyGameSource : NSObject
- (instancetype)initWithRoot:(NSURL *)root;
@property(nonatomic, readonly) NSString *name;            /* nil before one is chosen */
@property(nonatomic, readonly) NSString *place;           /* a drive's name, or nil on this device */
/* The zip, ready to open, or nil while its drive is away. Any thread. */
- (NSURL *)open;
- (BOOL)remember:(NSURL *)zip error:(NSError **)error;    /* zip is one the player just chose, with access already begun */
- (void)forget;
/* For ios/GameMove.m, which has a zip put into a folder that the player chose. A folder's bookmark finds the zip there and lets it
 * be removed again. place: {local: YES} for Documents, or {folder: bookmark}. moved tells one move from another. */
- (BOOL)remember:(NSURL *)zip in:(NSDictionary *)place moved:(NSString *)moved error:(NSError **)error;
@property(nonatomic, readonly) NSString *moved;
@property(nonatomic, readonly) NSDictionary *saved, *folderNote;       /* folderNote: nil for a zip that was picked by itself */
- (instancetype)initWithSaved:(NSDictionary *)saved;
/* The zip or folder that the Transplant app of the Mac handed over as it opened this game, or nil. The access lasts while the game runs. */
+ (NSURL *)given;
+ (NSData *)bookmarkOfFolder:(NSURL *)folder error:(NSError **)error;
+ (NSURL *)folderOfBookmark:(NSData *)bookmark scoped:(BOOL *)scoped;  /* nil while it is not there. The caller ends the access */
- (unsigned long long)size;                               /* what the zip takes on its disk, or 0 while it is away */
@end
