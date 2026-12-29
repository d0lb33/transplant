// Use a real file descriptor so an abrupt exit cannot strand the runtime's
// fatal signal report in an asynchronous logging queue.
#import <UIKit/UIKit.h>
#import "Diagnostics.h"
#include <fcntl.h>
#include <mach/mach.h>
#include <dlfcn.h>
#include <sys/stat.h>
#include <sys/utsname.h>
#include <unistd.h>

static NSURL *folder;
static NSUncaughtExceptionHandler *previousHandler;
static double started;

double daisy_logs_time(void) { return NSProcessInfo.processInfo.systemUptime - started; }

static NSURL *logURL(NSString *name) {
    return [folder URLByAppendingPathComponent:name];
}

static void reportException(NSException *exception) {
    fprintf(stderr, "DAISY uncaught %s: %s\n%s\n", exception.name.UTF8String,
            exception.reason.UTF8String ?: "", [exception.callStackSymbols componentsJoinedByString:@"\n"].UTF8String);
    if (previousHandler) previousHandler(exception);
}

static void header(void) {
    struct utsname machine;
    uname(&machine);
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    Dl_info own = {0};
    dladdr((const void *)header, &own);     // the app's program, or its engine (ios/Engine.h)
    fprintf(stderr, "DAISY %s v%s (%s) | %s | %s | %s | image=%p | %s\n",
            NSBundle.mainBundle.bundleIdentifier.UTF8String ?: "test",
            [info[@"CFBundleShortVersionString"] UTF8String] ?: "?",
            [info[@"CFBundleVersion"] UTF8String] ?: "?", machine.machine,
            NSProcessInfo.processInfo.operatingSystemVersionString.UTF8String,
            TARGET_OS_SIMULATOR ? "simulator" : "device", own.dli_fbase,
            NSDate.date.description.UTF8String);
}

// Rotate once per launch and when the live file grows beyond the limit.
// A failed open leaves the previous stderr destination intact.
static BOOL rotate(void) {
    NSURL *current = logURL(@"Current.log");
    NSURL *next = logURL(@"New.log");
    int fd = open(next.fileSystemRepresentation,
                  O_WRONLY | O_CREAT | O_TRUNC | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0) return NO;
    rename(logURL(@"Previous.log").fileSystemRepresentation, logURL(@"Older.log").fileSystemRepresentation);
    rename(current.fileSystemRepresentation, logURL(@"Previous.log").fileSystemRepresentation);
    BOOL ok = rename(next.fileSystemRepresentation, current.fileSystemRepresentation) == 0 &&
              dup2(fd, STDERR_FILENO) >= 0;
    if (fd != STDERR_FILENO) close(fd);
    if (ok) header();
    return ok;
}

static void snapshot(const char *event) {
    struct stat status;
    if (fstat(STDERR_FILENO, &status) == 0 && status.st_size > 4 * 1024 * 1024) rotate();
    task_vm_info_data_t vm = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count);
    fprintf(stderr,"DAISY +%.1fs %s | footprint=%llu MiB thermal=%ld\n",
            daisy_logs_time(), event,
            (unsigned long long)(vm.phys_footprint >> 20), (long)NSProcessInfo.processInfo.thermalState);
}

void daisy_logs_start(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *documents = [fm URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    folder = [documents URLByAppendingPathComponent:@"DAISY Logs" isDirectory:YES];
    if (!folder || ![fm createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil]) return;
    [folder setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    started = NSProcessInfo.processInfo.systemUptime;
    setvbuf(stderr, NULL, _IONBF, 0);
    if (!rotate()) return;
    previousHandler = NSGetUncaughtExceptionHandler();
    NSSetUncaughtExceptionHandler(reportException);
    snapshot("launch");
    for (NSString *name in @[UIApplicationDidBecomeActiveNotification, UIApplicationDidEnterBackgroundNotification,
                             UIApplicationDidReceiveMemoryWarningNotification, UIApplicationWillTerminateNotification,
                             NSProcessInfoThermalStateDidChangeNotification]) {
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(NSNotification *note) { snapshot(note.name.UTF8String); }];
    }
    [NSTimer scheduledTimerWithTimeInterval:10 repeats:YES block:^(NSTimer *timer) { snapshot("running"); }];
}

void daisy_logs_share(UIView *button, UIViewController *vc) {
    if (!vc || vc.presentedViewController) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *dir = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
    [fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSMutableArray *items = [NSMutableArray array];
    for (NSString *name in @[@"Current.log", @"Previous.log", @"Older.log"]) {
        NSURL *dest = [dir URLByAppendingPathComponent:name];
        if (folder && [fm copyItemAtURL:logURL(name) toURL:dest error:nil]) [items addObject:dest];
    }
    if (!items.count) {
        [fm removeItemAtURL:dir error:nil];
        [button setAccessibilityHint:@"No logs available"];
        return;
    }
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:items applicationActivities:nil];
    share.popoverPresentationController.sourceView = vc.view;
    share.popoverPresentationController.sourceRect = [button convertRect:button.bounds toView:vc.view];
    share.completionWithItemsHandler = ^(UIActivityType type, BOOL completed, NSArray *returned, NSError *error) {
        [fm removeItemAtURL:dir error:nil];
    };
    [vc presentViewController:share animated:YES completion:nil];
}
