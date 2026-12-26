// save_sync_main <base> <device> <what> …   Each device is <base>/<device>: game (its folder), notes, Backups. "-" in front: the game is not installed there.
//   look | is <other> | give <other> [chosen] | keep <other> | cleared | use <backup> | dies <other> (while it takes) | zip <folder> <file>
#import "SaveSync.h"
#include <stdio.h>
static DaisySaveCopy *copyOf(NSURL *base, NSString *name) {
    BOOL away = [name hasPrefix:@"-"];
    if (away) name = [name substringFromIndex:1];
    NSURL *u = [base URLByAppendingPathComponent:name];
    DaisySaveCopy *c = [[DaisySaveCopy alloc] initWithNotes:[u URLByAppendingPathComponent:@"notes"] game:@"test.game" title:@"Test" device:[@"id-" stringByAppendingString:name] called:name backups:[u URLByAppendingPathComponent:@"Backups"]];
    if (!away) c.saves = [[DaisySaves alloc] initWithRoot:[u URLByAppendingPathComponent:@"game"] manifest:[u URLByAppendingPathComponent:@"GameFiles.plist"] game:@"test.game" title:@"Test"];
    return c;
}
int main(int c, char **a) { @autoreleasepool {
    NSURL *base = [NSURL fileURLWithPath:@(a[1])];
    DaisySaveCopy *me = copyOf(base, @(a[2]));
    NSString *what = @(a[3]);
    NSError *e = nil;
    if ([what isEqual:@"use"]) { if (![me use:[NSURL fileURLWithPath:@(a[4])] error:&e]) printf("error: %s\n", e.localizedDescription.UTF8String); return e != nil; }
    if ([what isEqual:@"cleared"]) { [me look]; [me.saves removeWithOriginals:NO error:&e]; [me cleared]; return 0; }
    if ([what isEqual:@"zip"]) return !daisy_zip_folder([NSURL fileURLWithPath:@(a[4])], [NSURL fileURLWithPath:@(a[5])], [NSSet setWithObject:@"mine"], nil, &e);
    NSDictionary *mine = [me look];
    if ([what isEqual:@"look"]) {
        puts([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:mine options:NSJSONWritingSortedKeys error:nil] encoding:NSUTF8StringEncoding].UTF8String);
        return !daisy_saves_head(mine);
    }
    DaisySaveCopy *other = copyOf(base, @(a[4]));
    NSDictionary *its = [other look];
    if ([what isEqual:@"is"]) { DaisySaveIs i = daisy_saves_compare(mine, its); if (i == SavesSame) { [me merge:its]; [other merge:mine]; } puts(((const char *[]){"same", "ours", "theirs", "split"})[i]); return 0; }
    if ([what isEqual:@"keep"]) { [me keepOver:its]; return 0; }
    if (daisy_saves_compare(mine, its) == SavesSame) { [me merge:its]; [other merge:mine]; puts("same"); return 0; }
    NSURL *zip = [me pack:&e];
    if (!zip) { printf("error: %s\n", e.localizedDescription.UTF8String); return 1; }
    if ([what isEqual:@"dies"]) setenv("DAISY_SAVES_TEST_DIE", "1", 1);
    if ([what isEqual:@"fails"]) setenv("DAISY_SAVES_TEST_FAIL", "1", 1);
    BOOL ok = [other take:zip head:me.head chosen:c > 5 error:&e];
    [me packed];
    if (ok) [me merge:other.head];          // the answer has it
    puts(ok ? "given" : [@"error: " stringByAppendingString:e.localizedDescription].UTF8String);
    return !ok;
} }
