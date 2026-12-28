// A mod that names an app is for the game whose list it is added to, not for the app that adds it (ios/ModPackage.m).
#import "Mods.h"
#undef NDEBUG
#include <assert.h>
int main(int argc, char **argv) { @autoreleasepool {
    (void)argc;
    NSString *at = [@(argv[1]) stringByAppendingPathComponent:@"mod"], *files = [at stringByAppendingPathComponent:@"files"];
    assert([NSFileManager.defaultManager createDirectoryAtPath:files withIntermediateDirectories:YES attributes:nil error:nil]);
    [@"{\"name\":\"A\",\"bundleID\":\"local.test.Game\"}" writeToFile:[at stringByAppendingPathComponent:@"manifest.json"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"x" writeToFile:[files stringByAppendingPathComponent:@"a.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSURL *u = [NSURL fileURLWithPath:at isDirectory:YES]; NSError *e = nil;
    assert(daisy_mod_package(u, &e)[@"blocked"]);
    daisy_mods_of(@"local.test.Game"); assert(daisy_mod_package(u, &e) && !daisy_mod_package(u, &e)[@"blocked"]);
    daisy_mods_of(@"local.test.Other"); assert(daisy_mod_package(u, &e)[@"blocked"]);
    puts("ok"); } return 0; }
