/* Simulator-only translation unit for the two outgoing transfer screens.
 * Count reads of the library from the UI, including the first progress event. */
#import "../../ios/Library.h"
static int scans;
static NSArray<DaisyGame *> *countedGames(BOOL samples) {
    if (NSThread.isMainThread) scans++;
    return daisy_games(samples);
}
#define daisy_games countedGames
#define daisy_library startLibrary
#include "../../ios/LibraryUI.m"
#undef daisy_library
#undef daisy_games

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "share UI failed: %s\n", #x); return; } } while (0)
static void exercise(void) {
    DaisyGame *game = shelfGames().firstObject;
    CHECK(game && game.cover);
    DaisySendTo *send = [DaisySendTo new];
    send.game = game;
    [send loadViewIfNeeded];
    DaisyDevicePage *peer = [DaisyDevicePage new];
    peer.peer = @{@"name": @"Test iPad", @"model": @"iPad", @"id": @"tablet"};
    [peer loadViewIfNeeded];
    DaisySending *out = [DaisySending new];
    [out setValue:game.ident forKey:@"game"];
    [out setValue:game.name forKey:@"title"];
    [out setValue:peer.peer forKey:@"peer"];
    [out setValue:@1000 forKey:@"total"];
    [nearby() setValue:out forKey:@"out"];
    void (^update)(DaisyOutIs) = ^(DaisyOutIs state) {
        [out setValue:@(state) forKey:@"is"];
        [NSNotificationCenter.defaultCenter postNotificationName:DaisyNearbyChanged object:nearby()];
    };
    int before = scans;
    update(OutPreparing);
    NSArray *rows = send.groups, *devices = peer.groups;
    DaisyRow *row = rows[0][1][0];
    CHECK([row.view isKindOfClass:DaisyArrival.class]);
    UIImageView *image = [row.view valueForKey:@"picture"];
    CHECK(image.image == game.cover);
    for (int i = 0; i < 1000; i++) @autoreleasepool {
        [out setValue:@(i) forKey:@"done"];
        update(i == 200 ? OutPaused : i == 400 ? OutWaiting : OutSending);
        CHECK(rows == send.groups && devices == peer.groups);
    }
    UILabel *percent = [row.view valueForKey:@"percent"];
    CHECK([percent.text isEqual:@"99%"]);
    update(OutChecking);
    update(OutDone);
    CHECK(rows != send.groups && devices != peer.groups);
    CHECK(scans == before);
    fprintf(stderr, "share UI passed: 1000 updates, no library scans\n");
}
void daisy_library(UIWindow *over, dispatch_block_t chosen) {
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"DaisySampleGames"];
    startLibrary(over, chosen);
    dispatch_async(dispatch_get_main_queue(), ^{ exercise(); });
}
