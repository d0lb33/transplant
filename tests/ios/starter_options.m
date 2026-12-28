// The options of an Unreal game's starter come before the player's (ios/LaunchOptions.h).
#import "LaunchOptions.h"
#undef NDEBUG
#include <assert.h>
const char *daisy_built_options(void) { return "-w,a b"; }
static NSString *with(id first, NSString *own) { return daisy_options_line(daisy_with_starter(daisy_starter_options(first ? @{@"DaisyStarterOptions": first} : @{}), daisy_split_options(own))); }
int main(void) { @autoreleasepool {
    assert([with(@[@"Kiln"], @"-x \"a b\"") isEqual:@"Kiln -x \"a b\""]);
    assert([with(@[@"Kiln"], @"kiln -x") isEqual:@"kiln -x"]);
    assert([with(@[@"Kiln"], @"") isEqual:@"Kiln"]);              // the player's line is empty: the game still finds its files
    assert([with(@[@"Kiln", @"-log"], @"Kiln") isEqual:@"Kiln -log Kiln"]);
    assert([with(nil, @"-x") isEqual:@"-x"] && [with(@"Kiln", @"-x") isEqual:@"-x"] && [with(@[@1], @"-x") isEqual:@"-x"]);
    assert(!daisy_starter_note(@{}).length && [daisy_starter_note(@{@"DaisyStarterOptions": @[@"Kiln"]}) containsString:@"adds Kiln in front"]);
    char *av[8];
    assert(daisy_start_options(av, 8) == 2 && !strcmp(av[1], "a b"));     // a program without a starter
    puts("passed"); } return 0; }
