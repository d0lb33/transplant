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
- (unsigned long long)size;                               /* what the zip takes on its disk, or 0 while it is away */
@end
