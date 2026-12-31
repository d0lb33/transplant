/* The file picker of iOS for a program that asks its system to choose a file: macios/kit/Things.m, w64/menu.h and
 * ios/user32_uikit.m, each with a FILE_PANEL class of its own. Fits code with and without ARC.
 *
 * The program gets the file itself, not a copy: the picker lets the app into it until the app ends, so saving over an opened
 * file works. For a file to save, an empty one is put where the person chooses, and the program writes into it. It may write
 * nothing beside it: iOS lets it into the file, not the folder. */
#pragma once
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#if __has_feature(objc_arc)
#define PANEL_KEEP(x) (x)
#else
#define PANEL_KEEP(x) [(x) retain]              /* a dialog is rare, and what it leaves is small */
#endif

/* The endings in patterns such as "*.txt;*.doc". An empty list: every file. */
static NSArray<NSString *> *panel_endings(NSArray<NSString *> *patterns) {
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *some in patterns) for (NSString *p in [some componentsSeparatedByString:@";"]) {
        NSString *one = [p stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!one.length) continue;
        NSString *end = one.pathExtension.lowercaseString;
        if (!end.length || [end rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"*?"]].length) return @[];
        if (![found containsObject:end]) [found addObject:end];
    }
    return found;
}
/* A name to save under: without a folder, and with an ending when the program names one. */
static NSString *panel_name(NSString *name, NSString *ending) {
    name = [[name stringByReplacingOccurrencesOfString:@"\\" withString:@"/"] lastPathComponent];
    if (!name.length || [name isEqual:@"/"] || [name isEqual:@"."] || [name isEqual:@".."]) name = @"Untitled";
    while ([ending hasPrefix:@"."]) ending = [ending substringFromIndex:1];
    return ending.length && !name.pathExtension.length ? [name stringByAppendingPathExtension:ending] : name;
}
/* Of data: for an ending that no app has declared, iOS otherwise makes up a kind that no file has, and the picker greys the file out */
static NSArray<UTType *> *panel_types(NSArray<NSString *> *endings, BOOL folder) {
    if (folder) return @[UTTypeFolder];
    NSMutableArray *types = [NSMutableArray array];
    for (NSString *e in endings) for (UTType *t in [UTType typesWithTag:e tagClass:UTTagClassFilenameExtension conformingToType:UTTypeData]) if (![types containsObject:t]) [types addObject:t];
    return types.count ? types : @[UTTypeItem];
}

@interface FILE_PANEL : NSObject <UIDocumentPickerDelegate>
@property(nonatomic, copy) void (^done)(NSArray<NSURL *> *);
@end
@implementation FILE_PANEL
- (void)end:(NSArray<NSURL *> *)urls { void (^d)(NSArray *) = PANEL_KEEP(self.done); self.done = nil; if (d) d(urls); }      // once
- (void)documentPicker:(UIDocumentPickerViewController *)p didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls { (void)p; [self end:urls]; }
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)p { (void)p; [self end:nil]; }
@end

/* LiveContainer runs the app inside its own, where the picker gives nothing back: a list of what is in Documents instead */
static BOOL panel_listed(void) { return getenv("LC_HOME_PATH") != NULL; }
/* The picker needs the main queue, and so do alerts. A program that asks from a block on that queue holds it until the answer, and
 * nothing it is shown would take a touch: found out by whether another block still runs. */
static BOOL panel_held(void) {
    __block BOOL ran = NO; dispatch_async(dispatch_get_main_queue(), ^{ ran = YES; });
    for (CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + 0.5; !ran && CFAbsoluteTimeGetCurrent() < end; ) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
    return !ran;
}
/* A place in a folder that takes no file that is there */
static NSURL *panel_free(NSURL *folder, NSString *name) {
    NSURL *u = [folder URLByAppendingPathComponent:name];
    for (int n = 2; [NSFileManager.defaultManager fileExistsAtPath:u.path]; n++) {
        NSString *next = [NSString stringWithFormat:@"%@ %d", name.stringByDeletingPathExtension, n];
        u = [folder URLByAppendingPathComponent:name.pathExtension.length ? [next stringByAppendingPathExtension:name.pathExtension] : next];
    }
    return u;
}
static void panel_list(UIViewController *over, NSArray<NSString *> *endings, void (^done)(NSArray<NSURL *> *)) {
    NSURL *in = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Open" message:@"Files in the Documents folder of this app" preferredStyle:UIAlertControllerStyleAlert];
    NSArray *all = [[NSFileManager.defaultManager contentsOfDirectoryAtURL:in includingPropertiesForKeys:@[NSURLIsDirectoryKey] options:NSDirectoryEnumerationSkipsHiddenFiles error:nil]
        sortedArrayUsingComparator:^NSComparisonResult(NSURL *x, NSURL *y) { return [x.lastPathComponent localizedStandardCompare:y.lastPathComponent]; }];
    for (NSURL *u in all) {
        NSNumber *folder = nil; [u getResourceValue:&folder forKey:NSURLIsDirectoryKey error:nil];
        if (folder.boolValue || (endings.count && ![endings containsObject:u.pathExtension.lowercaseString])) continue;
        [a addAction:[UIAlertAction actionWithTitle:u.lastPathComponent style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { (void)x; done(@[u]); }]];
    }
    if (!a.actions.count) a.message = @"There is no file to open in the Documents folder of this app.";
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) { (void)x; done(nil); }]];
    [over presentViewController:a animated:YES completion:nil];
}

/* Main thread. done gets the files' URLs, which stay open to the app, or nil. */
static void panel_show(UIViewController *over, BOOL save, BOOL many, BOOL folder, NSArray<NSString *> *endings, NSString *name, void (^done)(NSArray<NSURL *> *)) {
    while (over.presentedViewController && !over.presentedViewController.isBeingDismissed) over = over.presentedViewController;
    if (!over) { done(nil); return; }
    NSFileManager *files = NSFileManager.defaultManager;
    if (panel_listed() && !folder) {
        if (!save) panel_list(over, endings, done);
        else done(@[panel_free([files URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject, name)]);
        return;
    }
    static FILE_PANEL *asked;                   // the picker does not keep its delegate
    asked = [FILE_PANEL new];
    NSURL *own = nil;
    UIDocumentPickerViewController *p;
    if (save) {
        own = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES] URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        NSURL *empty = [own URLByAppendingPathComponent:name];
        if (![files createDirectoryAtURL:own withIntermediateDirectories:YES attributes:nil error:nil] || ![[NSData data] writeToURL:empty atomically:NO]) { done(nil); return; }
        p = [[UIDocumentPickerViewController alloc] initForExportingURLs:@[empty] asCopy:NO];
    } else {
        p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:panel_types(endings, folder) asCopy:NO];
        p.allowsMultipleSelection = many;
    }
    p.shouldShowFileExtensions = YES;
    p.delegate = asked;
    asked.done = ^(NSArray<NSURL *> *urls) {
        for (NSURL *u in urls) [u startAccessingSecurityScopedResource];     // to the end of the app: the program may read and save at any time
        if (own) [files removeItemAtURL:own error:nil];
        [NSNotificationCenter.defaultCenter postNotificationName:@"DaisyCovered" object:nil];
        done(urls.count ? urls : nil);
    };
    [over presentViewController:p animated:YES completion:^{ [NSNotificationCenter.defaultCenter postNotificationName:@"DaisyCovered" object:nil]; }];
}

/* Asks and waits, on any thread. over: the view controller of the game, asked on the main thread. nil: cancelled. */
static NSArray<NSURL *> *panel_ask(UIViewController *(^over)(void), BOOL save, BOOL many, BOOL folder, NSArray<NSString *> *endings, NSString *name) {
    __block NSArray *chosen = nil; __block BOOL ended = NO;
    dispatch_semaphore_t wait = dispatch_semaphore_create(0);
    if (NSThread.isMainThread && panel_held()) { fprintf(stderr, "a file window cannot be shown from a block on the main queue: cancelled\n"); return nil; }
    void (^ask)(void) = ^{ panel_show(over(), save, many, folder, endings, name, ^(NSArray<NSURL *> *urls) { chosen = PANEL_KEEP(urls); ended = YES; dispatch_semaphore_signal(wait); }); };
    if (NSThread.isMainThread) { ask(); while (!ended) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, true); }
    else { dispatch_async(dispatch_get_main_queue(), ask); dispatch_semaphore_wait(wait, DISPATCH_TIME_FOREVER); }
    return chosen;
}
/* Windows tells of several files as one folder and their names, so those of another folder are left out */
__attribute__((unused)) static NSArray<NSString *> *panel_paths(NSArray<NSURL *> *urls) {
    NSMutableArray *paths = [NSMutableArray array];
    for (NSURL *u in urls) if (!paths.count || [[paths[0] stringByDeletingLastPathComponent] isEqual:u.path.stringByDeletingLastPathComponent]) [paths addObject:u.path];
    return paths;
}
/* The patterns of a Windows filter: a name and its patterns, and so on */
__attribute__((unused)) static NSArray<NSString *> *panel_filter(NSArray<NSString *> *parts) {
    NSMutableArray *patterns = [NSMutableArray array];
    for (NSUInteger i = 1; i < parts.count; i += 2) [patterns addObject:parts[i]];
    return panel_endings(patterns);
}
