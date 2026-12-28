// A game on a Mac takes its launch options from the Transplant app, and keeps them (ios/LaunchOptions.h).
#import "LaunchOptions.h"
#undef NDEBUG
#include <assert.h>
const char *daisy_built_options(void) { return "-w,a b"; }
static NSString *starts(void) { char *av[8]; int n = daisy_start_options(av, 8); NSMutableArray *a = [NSMutableArray array]; for (int i = 0; i < n; i++) [a addObject:@(av[i])]; return daisy_options_line(a); }
int main(void) { @autoreleasepool {
    [NSUserDefaults.standardUserDefaults removeObjectForKey:daisyOptionsKey];
    assert(!daisy_from_transplant() && [starts() isEqual:@"-w \"a b\""]);                   // opened from the Finder, never from Transplant: the build's
    setenv("DAISY_OPTIONS", "-dx12 \"c d\"", 1);
    assert(!daisy_from_transplant() && [starts() isEqual:@"-dx12 \"c d\""]);
    unsetenv("DAISY_OPTIONS"); assert(!daisy_from_transplant() && [starts() isEqual:@"-dx12 \"c d\""]);      // later from the Finder
    setenv("DAISY_OPTIONS", "", 1); assert(!daisy_from_transplant() && !starts().length);   // all taken away
    setenv("DAISY_OPTIONS", "-w \"a b\"", 1); setenv("DAISY_NO_MODS", "1", 1);
    assert(daisy_from_transplant() && !daisy_own_options());                                // the build's again, and a later build's too
    [NSUserDefaults.standardUserDefaults removeObjectForKey:daisyOptionsKey]; [NSUserDefaults.standardUserDefaults removeObjectForKey:daisyOptionsAtKey];
    puts("ok"); } return 0; }
