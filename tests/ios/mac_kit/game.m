// A small Mac game: a window, a timer, a library of its own, and functions that iOS does not have.
#import <Cocoa/Cocoa.h>
#include <Carbon/Carbon.h>
extern int helper(int);
int main(int argc, const char **argv) { @autoreleasepool {
    [NSApplication sharedApplication];
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 640, 360) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    w.title = @"Probe";
    [w makeKeyAndOrderFront:nil];
    if (GetCurrentKeyModifiers() == 0xffffffff || AXIsProcessTrusted()) puts("unlikely");
    [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:NO block:^(NSTimer *t) { exit(helper(argc)); }];
    [NSApp run];
} return 9; }
