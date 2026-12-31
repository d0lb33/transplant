// Files Test as a Mac game (files_game.c is the one for Windows)
#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
static void say(NSString *s) { fprintf(stderr, "files: %s\n", s.UTF8String); }
int main(void) { @autoreleasepool {
    NSApplication *app = NSApplication.sharedApplication;
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 640, 480) styleMask:1 backing:2 defer:NO]; [w makeKeyAndOrderFront:nil];
    [NSTimer scheduledTimerWithTimeInterval:2 repeats:NO block:^(NSTimer *t) {
        say(@"ready");
        NSOpenPanel *o = [NSOpenPanel openPanel]; o.allowedContentTypes = @[[UTType typeWithFilenameExtension:@"cps"], UTTypePlainText];
        if ([o runModal] == NSModalResponseOK) {
            say([@"opened " stringByAppendingString:o.URL.path]); say([@"it says " stringByAppendingString:[NSString stringWithContentsOfURL:o.URL encoding:4 error:nil] ?: @"FAILED"]);
            FILE *f = fopen(o.URL.path.UTF8String, "a"); if (f) { fputs("+", f); fclose(f); } else say(@"FAILED to write");
        } else say(@"cancelled");
        NSSavePanel *s = [NSSavePanel savePanel]; s.nameFieldStringValue = @"from the Mac game"; s.allowedFileTypes = @[@"cps"];
        [s beginSheetModalForWindow:w completionHandler:^(NSModalResponse r) {
            NSError *e = nil;
            if (r != NSModalResponseOK) say(@"cancelled");
            else say([[@"saved by the game" writeToURL:s.URL atomically:YES encoding:4 error:&e] ? @"saved " : [NSString stringWithFormat:@"FAILED to save (%@) ", e.localizedDescription] stringByAppendingString:s.URL.path]);
            dispatch_async(dispatch_get_main_queue(), ^{            // from here the picker cannot be shown: cancelled at once
                NSOpenPanel *again = [NSOpenPanel openPanel]; again.allowedFileTypes = @[@"cps"];
                say([again runModal] == NSModalResponseOK ? [@"listed " stringByAppendingString:again.URL.path] : @"cancelled");
                NSSavePanel *last = [NSSavePanel savePanel]; last.nameFieldStringValue = @"hello.cps";
                say([last runModal] == NSModalResponseOK ? [@"would save " stringByAppendingString:last.URL.path] : @"cancelled");
                say(@"end");
            });
        }];
    }];
    [app run];
} }
