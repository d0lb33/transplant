// saves_main backup <root> <manifest or -> <folder> | restore <root> <manifest or -> <zip> | delete <root> <manifest or -> [originals] | files <root> <manifest or ->
#import "Saves.h"
#include <stdio.h>
int main(int c, char **a) { @autoreleasepool {
    DaisySaves *s = [[DaisySaves alloc] initWithRoot:[NSURL fileURLWithPath:@(a[2])] manifest:strcmp(a[3], "-") ? [NSURL fileURLWithPath:@(a[3])] : nil game:@"test.game" title:@"Test: Game"];
    s.macGame = getenv("MAC_GAME") != NULL;
    NSError *e = nil;
    if (!strcmp(a[1], "files")) { for (NSString *f in [[s files].allKeys sortedArrayUsingSelector:@selector(compare:)]) puts(f.UTF8String); return 0; }
    if (!strcmp(a[1], "backup")) {
        NSURL *u = [s backUpInto:[NSURL fileURLWithPath:@(a[4])] device:@"iPad" why:nil progress:nil error:&e];
        if (u) puts(u.path.UTF8String);
    } else if (!strcmp(a[1], "restore")) [s restore:[NSURL fileURLWithPath:@(a[4])] error:&e];
    else [s removeWithOriginals:c > 4 error:&e];
    if (e) printf("error: %s\n", e.localizedDescription.UTF8String);
    return e != nil;
} }
