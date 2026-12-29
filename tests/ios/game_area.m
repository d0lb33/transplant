// A game's windows are below the title bar of a window on a Mac, and have all of it in full screen (ios/GameArea.h)
#include "../../ios/GameArea.h"
#include <stdio.h>
@interface Shown : UIView @property(nonatomic) UIEdgeInsets safe; @end
@implementation Shown
- (UIEdgeInsets)safeAreaInsets { return self.safe; }
@end
int main(void) { @autoreleasepool {
    Shown *v = [[Shown alloc] initWithFrame:CGRectMake(0, 0, 1200, 750)];
    UIView *game = [UIView new]; [v addSubview:game];
    UIEdgeInsets both[] = {UIEdgeInsetsMake(32, 7, 9, 7), UIEdgeInsetsZero};
    for (int i = 0; i < 2; i++) {
        v.safe = both[i]; daisy_place_game(v, game); CGRect g = game.frame;
        printf("%g %g %g %g under %g\n", g.origin.x, g.origin.y, g.size.width, g.size.height, v.subviews[0].frame.size.height); }
    return v.subviews.count != 2; } }
