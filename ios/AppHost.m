/* Generic UIKit host for DAISY iOS / iPadOS applications.
 *
 * Lifecycle:
 *  1. Initializes the 4 GB ARM64 guest window (pe2_arm64_init_window) on startup.
 *  2. Brings Application Support/<AppName>/data up to date with the bundled `data/` (ios/seed_data.m), or, for an app
 *     built with --external-data, has it from the game zip or folder the player chose. ios/Launcher.m comes first.
 *  3. Starts optional Steam verification / Keychain offline profile (pe2_ios_steam_begin).
 *  4. Runs the lifted 32-bit Windows executable on a dedicated guest thread while UIKit owns the main thread.
 *     A build with --launcher runs that program first, on a runtime of its own (ios/GuestHost.h).
 *  5. Catches ExitProcess / TerminateProcess gracefully via pe2_host_exit (ios/GuestRun.m) so the app displays status & Relaunch.
 */
#import "Mods.h"
#import <UIKit/UIKit.h>
#ifdef DAISY_IOS_DIAGNOSTICS
#import "Diagnostics.h"
#endif
#ifdef DAISY_TOUCH_CONTROLLER
#import "TouchController.h"
#endif
#include "../runtime/Background.h"
#include "GameArea.h"
#include "MacWindow.h"
#import "daisy_ios.h"
#import "seed_data.h"
#import "LaunchOptions.h"
#import "Launcher.h"
#import "GuestHost.h"
#include <dlfcn.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

extern void pe2_set_cwd_win(const char *path);
extern void pe2_set_cmdline(const char *exe_win, int argc, char **argv);
#ifdef DAISY_LIBRARY_HOST
#import "Library.h"
#import "Engine64.h"
#import "Engine.h"
#import "MacControls.h"
void pe2_keep_window(uint64_t base, uint64_t end);     /* runtime/arm64/glue.c. Not in a header of it: those are part of what a built game has to fit */
#else
__attribute__((weak)) const char *pe2_ios_args = NULL;     /* ios_manifest.c has the build's own */
#endif
const char *daisy_built_options(void) { return pe2_ios_args ?: ""; }
extern const char *pe2_module_rel(const char *name);

NSString *const DaisyIOSStatusNotification = @"DaisyIOSStatusNotification";

void pe2_ios_report_status(NSString *message) {
    if (!message) return;
    NSLog(@"[DAISY iOS] %@", message);
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:DaisyIOSStatusNotification object:message];
    });
}

static NSString *appDisplayName(void) {
#ifdef DAISY_LIBRARY_HOST       // only to say it: files are kept elsewhere
    if (daisy_launch_name) return daisy_launch_name;
#endif
    if (pe2_ios_app_name && pe2_ios_app_name[0]) return [NSString stringWithUTF8String:pe2_ios_app_name];
    NSString *name = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleDisplayName"]
                  ?: [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleName"];
    return name.length ? name : @"DAISYGame";
}

/* Writable game folder: Application Support/<AppName>, with data/ kept up to date by ios/seed_data.m. */
static NSURL *gameRoot(void) {
#ifdef DAISY_LIBRARY_HOST
    return daisy_library_root();
#endif
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                          inDomains:NSUserDomainMask].firstObject;
    return [support URLByAppendingPathComponent:appDisplayName() isDirectory:YES];
}

static NSURL *prepareWritableGameRoot(NSError **error) {
    NSURL *root = gameRoot();
    NSURL *data = daisy_seed_writable_data(root, !daisy_external_data(), ^(NSString *m) { pe2_ios_report_status(m); }, error);
    return data ? root : nil;
}

@interface DaisyRootViewController : UIViewController
@property(nonatomic, strong) UILabel *statusLabel;
@property(nonatomic, strong) UIButton *relaunchButton;
@property(nonatomic, copy) dispatch_block_t onRelaunch;
@property(nonatomic, strong) UIView *wideHost;
@property(nonatomic, readonly) UIView *windows;      // what the program's windows are in
@end

extern BOOL pe2_ios_wants_mouse_lock(void);

// ---------------------------------------------------------------- the launcher that comes before the game

static const DaisyLauncherGuest *front;         // the launcher's runtime while it runs; main thread
static pe2_handoff next;                        // the game as the launcher asked for it; next.exe is set once it has
static BOOL launcherEnded;                      // its runtime is used up: it can not run again in this process

static NSString *launcherPath(void) {
#ifdef DAISY_LIBRARY_HOST
    return [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks/GuestLauncher.dylib"];     // in the game's package
#endif
    return [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"GuestLauncher.dylib"];
}
static const DaisyLauncherGuest *loadLauncher(NSString **problem) {
    static const DaisyLauncherGuest *guest;
    if (guest) return guest;
    void *lib = dlopen(launcherPath().fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    DaisyLauncherEntry entry = lib ? (DaisyLauncherEntry)dlsym(lib, DAISY_LAUNCHER_ENTRY) : NULL;
    DaisyHost host = {
#define X(type, name, params, args) .name = name,
        DAISY_HOST_CALLS(X)
#undef X
        .bundle = (__bridge void *)NSBundle.mainBundle,
        .daisy_queue_start = daisy_queue_start, .daisy_queue_dispose = daisy_queue_dispose, .daisy_zip_open = daisy_zip_open,
    };
    if (entry) guest = entry(&host, sizeof host);
    if (!guest) *problem = lib ? @"The launcher was built from other sources than this app." : @(dlerror() ?: "The launcher could not be loaded.");
    return guest;
}

/* A launcher that stays open while its game runs. Here the game waits for it to close, so the player can close it. */
static UIAlertController *stillOpen;
static void askToLeave(UIViewController *over, const DaisyLauncherGuest *guest, double after) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (front != guest) return;
        if (guest->asked() < after || stillOpen) { askToLeave(over, guest, after); return; }
        NSLog(@"[DAISY iOS] unsupported: the launcher is still open %.0f s after it asked for the game", guest->asked());
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"The launcher is still open"
            message:@"The game starts after the launcher closes. Start the game now to close the launcher." preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"Start the Game" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { (void)x; stillOpen = nil; if (front == guest) guest->leave(); }]];
        [a addAction:[UIAlertAction actionWithTitle:@"Keep It Open" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) {
            (void)x; stillOpen = nil; askToLeave(over, guest, guest->asked() + 30);
        }]];
        stillOpen = a;
        [over presentViewController:a animated:YES completion:nil];
    });
}

/* Runs the launcher to its end. nil when the game is to start; else what to tell the player. */
static NSString *runLauncher(NSURL *root, DaisyRootViewController *over) {
    NSString *problem = nil;
    const DaisyLauncherGuest *guest = loadLauncher(&problem);
    if (!guest) return [@"Could not open the launcher.\n" stringByAppendingString:problem];
    dispatch_sync(dispatch_get_main_queue(), ^{
        front = guest;
        guest->attach(over.windows);
        askToLeave(over, guest, 10);
    });
    char game[600];
    snprintf(game, sizeof game, "%s\\%s", pe2_gamedir_win, pe2_module_rel(pe2_program_exe));
    DaisyEnd end = {0};
    guest->lend(pe2_mem, pe2_window_alias_end(), pe2_window_bytes());
    guest->run(root.fileSystemRepresentation, game, &end);
    BOOL go = guest->next(&next);
    dispatch_sync(dispatch_get_main_queue(), ^{
        front = NULL;
        [stillOpen dismissViewControllerAnimated:NO completion:nil];
        stillOpen = nil;
        [over setNeedsUpdateOfPrefersPointerLocked];
    });
    if (end.problem[0]) return [NSString stringWithFormat:@"The launcher could not start: %s", end.problem];
    CFTimeInterval t = CACurrentMediaTime();
    int left = guest->end();
    launcherEnded = YES;
    NSLog(@"[DAISY iOS] %s ended (code %u); its runtime stopped in %.2f s, %d threads left%s%s", guest->program,
          end.code, CACurrentMediaTime() - t, left, go ? ". Starting " : "", go ? next.exe : "");
    if (guest->borrowed()) {
        char why[160] = "it did not stop";
        if (left || pe2_reset_window(why, sizeof why))
            return [NSString stringWithFormat:@"The game could not take over from %s: %s.\nClose this app and open it again.", guest->program, why];
        NSLog(@"[DAISY iOS] %s ran in the game's memory, which is empty again", guest->program);
    }
    if (go) return nil;
    return [NSString stringWithFormat:@"%s closed without starting the game (code %u).\nClose this app and open it again to go back to it.",
            guest->program, end.code];
}

@implementation DaisyGameArea
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e { UIView *v = [super hitTest:p withEvent:e]; return v == self ? nil : v; }
@end

@implementation DaisyRootViewController {
    DaisyGameArea *_windows;
}
- (UIView *)windows {
    if (!_windows) {
        _windows = [[DaisyGameArea alloc] initWithFrame:daisy_game_area(self.view)];
        _windows.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self.view addSubview:_windows];
    }
    return _windows;
}
- (void)viewSafeAreaInsetsDidChange { [super viewSafeAreaInsetsDidChange]; [self.view setNeedsLayout]; }
#ifdef DAISY_LIBRARY_HOST
/* A 64-bit game has its windows in a view of this one, and a wide picture (ios/AppHost64.m). */
- (void)viewDidLayoutSubviews { [super viewDidLayoutSubviews]; daisy_place_game(self.view, _windows); if (self.wideHost && !daisy_mac) daisy_engine64.sized(self.wideHost); }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return self.wideHost ? UIInterfaceOrientationMaskLandscape : [super supportedInterfaceOrientations]; }
- (BOOL)prefersPointerLocked { return daisy_mac ? daisy_mac->locked() : daisy_wide ? daisy_engine64.wantsLock() : front ? front->wantsMouseLock() : pe2_ios_wants_mouse_lock(); }
#else
- (void)viewDidLayoutSubviews { [super viewDidLayoutSubviews]; daisy_place_game(self.view, _windows); }
- (BOOL)prefersPointerLocked { return front ? front->wantsMouseLock() : pe2_ios_wants_mouse_lock(); }
#endif
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;

    UILabel *label = [UILabel new];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.textColor = [UIColor colorWithWhite:0.92 alpha:1.0];
    label.font = [UIFont monospacedSystemFontOfSize:15 weight:UIFontWeightRegular];
    label.numberOfLines = 0;
    label.textAlignment = NSTextAlignmentCenter;
    label.text = [NSString stringWithFormat:@"Starting %@…", appDisplayName()];
    [self.view addSubview:label];
    self.statusLabel = label;

    UIButtonConfiguration *cfg = [UIButtonConfiguration filledButtonConfiguration];
    cfg.title = @"Relaunch";
    cfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    UIButton *btn = [UIButton buttonWithConfiguration:cfg primaryAction:[UIAction actionWithHandler:^(UIAction *action) {
        if (self.onRelaunch) self.onRelaunch();
    }]];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    btn.hidden = YES;
    [self.view addSubview:btn];
    self.relaunchButton = btn;

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:24],
        [label.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-24],
        [label.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
        [btn.topAnchor constraintEqualToAnchor:label.bottomAnchor constant:20],
        [btn.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
    ]];
}

- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
/* A thumb on a stick near an edge plays the game: iOS takes a second swipe there for its own gestures. */
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures { return UIRectEdgeAll; }

static NSSet<UIPress *> *keysTo(NSSet<UIPress *> *presses, BOOL down) {
#ifdef DAISY_LIBRARY_HOST
    if (daisy_mac) return daisy_mac->presses(presses, down) ? [NSSet set] : presses;
    if (daisy_wide) return daisy_engine64.presses(presses, down) ? [NSSet set] : presses;
#endif
    return front ? front->presses(presses, down) : pe2_ios_handle_presses(presses, down);
}
/* Key presses go to the first responder. The launcher is it until the game starts (daisy_launch). */
- (BOOL)canBecomeFirstResponder { return YES; }
- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    if (!self.presentedViewController) {      // else they are for the sheet over the game
#ifdef DAISY_TOUCH_CONTROLLER
        presses = daisy_touch_command(presses);
#endif
        if (presses.count) presses = keysTo(presses, YES);
    }
    if (presses.count) [super pressesBegan:presses withEvent:event];
}
- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    presses = keysTo(presses, NO);
    if (presses.count) [super pressesEnded:presses withEvent:event];
}
- (void)pressesCancelled:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    presses = keysTo(presses, NO);
    if (presses.count) [super pressesCancelled:presses withEvent:event];
}
@end

typedef struct {
    void (^completion)(NSString *summary);
    CFTypeRef host;                                     // the view controller its windows are on
} GuestLaunchCtx;

static void *guestThreadMain(void *arg) {
    pthread_setname_np("game main");
    @autoreleasepool {
        GuestLaunchCtx *ctx = (GuestLaunchCtx *)arg;
        void (^completion)(NSString *) = ctx->completion;
        DaisyRootViewController *host = CFBridgingRelease(ctx->host);
        free(ctx);

        char winErr[160] = {0};
#ifdef DAISY_LIBRARY_HOST
        if (daisy_engine64.letGo) { uint64_t kept[2]; daisy_engine64.letGo(kept); pe2_keep_window(kept[0], kept[1]); }
#endif
        if (pe2_arm64_init_window(winErr, sizeof winErr) != 0) {
#ifdef DAISY_LIBRARY_HOST
            if (daisy_engine64.logFree) daisy_engine64.logFree();
#endif
            NSString *msg = [NSString stringWithFormat:@"Memory layout failed: %s", winErr[0] ? winErr : "unknown"];
            if (completion) completion(msg);
            return NULL;
        }

        NSError *error = nil;
        NSURL *root = prepareWritableGameRoot(&error);
        if (!root) {
            NSString *msg = [NSString stringWithFormat:@"Could not prepare writable game data.\n%@",
                             error.localizedDescription ?: @"Unknown error"];
            if (completion) completion(msg);
            return NULL;
        }

#ifdef DAISY_MODS
        daisy_mod_start(root);
#endif
        setenv("PE2_ROOT", root.fileSystemRepresentation, 1);
        if (!next.exe && [NSFileManager.defaultManager fileExistsAtPath:launcherPath()]) {
            NSString *problem = runLauncher(root, host);
            if (problem) { if (completion) completion(problem); return NULL; }
            dispatch_sync(dispatch_get_main_queue(), ^{ pe2_ios_attach_windows(host.windows); });
        }
        static BOOL runtimeInitialized = NO;
        if (!runtimeInitialized) {
            char *argv[] = {(char *)pe2_program_exe, NULL};
            pe2_init(1, argv);
            runtimeInitialized = YES;
        }
        pe2_set_cwd_win(pe2_gamedir_win);

        char exeWin[512];
        snprintf(exeWin, sizeof exeWin, "%s\\%s", pe2_gamedir_win, pe2_module_rel(pe2_program_exe));
        const char *test = getenv("PE2_ARGS");
        char *rest = test ? strdup(test) : NULL, *av[64];
        int ac = test ? 0 : daisy_start_options(av, 64);
        for (char *t; ac < 64 && (t = strsep(&rest, ",")); ) if (*t) av[ac++] = t;
        pe2_set_cmdline(exeWin, ac, av);
        if (next.exe) {                                 // as the launcher started it, and again after a relaunch
            pe2_set_cwd_win(next.cwd);
            pe2_set_command(next.cmdline, ac, av);
            pe2_set_environment(next.env);
            pe2_set_launcher_pid(next.launcher_pid);
            next.launcher_pid = 0;
        }

#ifndef DAISY_GUEST_STEAM_API
        if (pe2_ios_steam_appid) pe2_ios_steam_begin();
#endif

        DaisyEnd end;
        daisy_run_program(pe2_program_exe, &end);
        NSString *summary = end.returned ? [NSString stringWithFormat:@"%@ exited normally.", appDisplayName()]
            : [NSString stringWithFormat:@"%@ exited (code %u at %#x).", appDisplayName(), end.code, end.caller];

#ifndef DAISY_GUEST_STEAM_API
        NSString *steamProblem = pe2_ios_steam_appid ? pe2_ios_steam_problem() : nil;
        if (steamProblem) summary = [summary stringByAppendingFormat:@"\n\n%@", steamProblem];
        if (pe2_ios_steam_appid) pe2_ios_steam_finish();
#endif
        if (completion) completion(summary);
    }
    return NULL;
}

@interface DaisySceneDelegate : UIResponder <UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow *window;
@property(nonatomic, strong) DaisyRootViewController *rootVC;
@property(nonatomic) BOOL running;
@end

@implementation DaisySceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    (void)session; (void)connectionOptions;
    if (![scene isKindOfClass:[UIWindowScene class]]) return;
    UIWindowScene *ws = (UIWindowScene *)scene;

    self.window = [[UIWindow alloc] initWithWindowScene:ws];
    self.rootVC = [DaisyRootViewController new];
    __weak typeof(self) weakSelf = self;
    self.rootVC.onRelaunch = ^{ [weakSelf startGame]; };
    self.window.rootViewController = self.rootVC;
    [self.window makeKeyAndVisible];
#if TARGET_OS_MACCATALYST
    daisy_mac_window(ws);
#endif
#if defined(DAISY_TOUCH_CONTROLLER) && !defined(DAISY_LIBRARY_HOST)
    daisy_touch_install(self.window);
#endif

    [NSNotificationCenter.defaultCenter addObserverForName:DaisyIOSStatusNotification
                                                    object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *note) {
        if ([note.object isKindOfClass:NSString.class]) {
            weakSelf.rootVC.statusLabel.text = note.object;
        }
    }];

#ifdef DAISY_LIBRARY_HOST
    [self chooseGame];
    NSSet<UIOpenURLContext *> *links = connectionOptions.URLContexts;
    if (links.count) dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf scene:scene openURLContexts:links]; });    // once the library is up
#else
    [self startGame];
#endif
}
#ifdef DAISY_LIBRARY_HOST
- (void)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)links { (void)scene; for (UIOpenURLContext *c in links) daisy_library_link(c.URL); }
#endif

#ifdef DAISY_LIBRARY_HOST
/* The library of games. Until one has started, any can. From then on this process belongs to that one: the library comes
 * back over it while it waits, and another game needs the app opened again (ios/Library.h). */
- (void)chooseGame {
    __weak typeof(self) weakSelf = self;
    daisy_launch_home = nil;
    daisy_library(self.window, ^{
        if (daisy_mac_game()) {
            weakSelf.running = YES;
            daisy_library_started();
            UIView *view = [[UIView alloc] initWithFrame:weakSelf.rootVC.view.bounds];
            view.backgroundColor = UIColor.blackColor;
            view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [weakSelf.rootVC.view addSubview:view];
            weakSelf.rootVC.wideHost = view;
            [weakSelf.rootVC setNeedsUpdateOfSupportedInterfaceOrientations];
            daisy_launch_home = ^{ daisy_library_pause(weakSelf.window); };
            daisy_touch_install(weakSelf.window);
            // The controls come with the first frame. A game that draws without Metal has none
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [NSNotificationCenter.defaultCenter postNotificationName:@"DaisyFirstFrame" object:nil]; });
            // Start outside the main dispatch queue. The game pumps UIKit events itself.
            [weakSelf performSelector:@selector(runMacGame:) withObject:@30 afterDelay:0.15];
            return;
        }
        daisy_touch_install(weakSelf.window);       // its keys are the game's
        [weakSelf startGame];
    });
}
#endif

#ifdef DAISY_LIBRARY_HOST
- (void)runMacGame:(NSNumber *)tries {
    CGSize s = self.rootVC.wideHost.bounds.size;
    if (s.width < s.height && tries.intValue > 0) {
        [self performSelector:_cmd withObject:@(tries.intValue - 1) afterDelay:0.05];
        return;
    }
    NSString *cwd = NSFileManager.defaultManager.currentDirectoryPath;
    int result = daisy_mac_start(self.rootVC.wideHost);
    [NSFileManager.defaultManager changeCurrentDirectoryPath:cwd];
    [self.rootVC.wideHost removeFromSuperview];
    self.rootVC.wideHost = nil;
    self.running = NO;
    daisy_library_spent();
    daisy_library_ended(result ? [NSString stringWithFormat:@"%@ closed with code %d.", appDisplayName(), result] : @"It exited normally.");
    [self chooseGame];
}

/* A 64-bit game asks for the size of the screen as it starts. A device held upright is still turning then, so the game waits
 * for the wide view. In a window that is narrow for good it starts after a second and a half, with that shape. */
- (void)runWide:(void (^)(NSString *))completion tries:(int)tries {
    CGSize s = self.rootVC.view.bounds.size;
    if (s.width < s.height && tries) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 20), dispatch_get_main_queue(), ^{ [self runWide:completion tries:tries - 1]; });
        return;
    }
    daisy_engine64.sized(self.rootVC.wideHost);
    daisy_engine64.run(gameRoot(), completion);
}
#endif

- (void)startGame {
    if (self.running) return;
    self.running = YES;
    self.rootVC.relaunchButton.hidden = YES;
    __weak typeof(self) weakSelf = self;
    daisy_launch(self.rootVC, gameRoot(), ^{ [weakSelf launchGuest]; });
}

- (void)launchGuest {
#ifdef DAISY_LIBRARY_HOST
    __weak typeof(self) host = self;
    daisy_library_started();
    daisy_launch_home = ^{ daisy_library_pause(host.window); };
#endif
    self.rootVC.statusLabel.text = [NSString stringWithFormat:@"Starting %@…", appDisplayName()];
    __weak typeof(self) weakSelf = self;
    void (^completion)(NSString *) = ^(NSString *summary) {
        NSLog(@"[DAISY iOS] %@", summary ?: @"Stopped.");
        dispatch_async(dispatch_get_main_queue(), ^{
#ifdef DAISY_LIBRARY_HOST
            if (daisy_wide || (launcherEnded && !next.exe)) daisy_library_spent();
#endif
            pe2_ios_remove_windows();
            weakSelf.running = NO;
            weakSelf.rootVC.statusLabel.text = summary ?: @"Stopped.";
#ifdef DAISY_LIBRARY_HOST
            daisy_library_ended(summary ?: @"Stopped.");
            [weakSelf chooseGame];
            return;
#endif
            weakSelf.rootVC.relaunchButton.hidden = launcherEnded && !next.exe;
        });
    };
#ifdef DAISY_LIBRARY_HOST
    if (daisy_wide) {
        UIView *wide = [[UIView alloc] initWithFrame:self.rootVC.view.bounds];
        wide.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self.rootVC.view addSubview:wide];
        self.rootVC.wideHost = wide;
        daisy_engine64.host(wide, self.rootVC);
        [self.rootVC setNeedsUpdateOfSupportedInterfaceOrientations];
        [self runWide:completion tries:30];
        return;
    }
#endif
    if (next.exe || ![NSFileManager.defaultManager fileExistsAtPath:launcherPath()]) pe2_ios_attach_windows(self.rootVC.windows);   // else the launcher's come first

    GuestLaunchCtx *ctx = calloc(1, sizeof(*ctx));
    ctx->host = CFBridgingRetain(self.rootVC);
    ctx->completion = completion;

    pthread_t th;
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, 8u << 20);
    pthread_attr_set_qos_class_np(&attr, QOS_CLASS_USER_INTERACTIVE, 0);   // its frames are what the player sees
    if (pthread_create(&th, &attr, guestThreadMain, ctx) == 0) {
        pthread_detach(th);
    } else {
        CFRelease(ctx->host);
        free(ctx);
        self.running = NO;
        self.rootVC.statusLabel.text = @"Could not create guest thread.";
        self.rootVC.relaunchButton.hidden = NO;
    }
    pthread_attr_destroy(&attr);
}
@end

@interface DaisyAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation DaisyAppDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    (void)application; (void)launchOptions;
    daisy_background_start();
#ifdef DAISY_LIBRARY_HOST
    if (daisy_engine64.logFree) daisy_engine64.logFree();
    __block id seen = [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        [NSNotificationCenter.defaultCenter removeObserver:seen]; seen = nil;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ daisy_engine_lives(); if (daisy_engine64.started) daisy_engine64.started(); });
    }];
#endif
    return YES;
}

- (UISceneConfiguration *)application:(UIApplication *)application
configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession
                              options:(UISceneConnectionOptions *)options {
    (void)application; (void)options;
    UISceneConfiguration *cfg = [[UISceneConfiguration alloc] initWithName:@"Default Configuration"
                                                              sessionRole:connectingSceneSession.role];
    cfg.delegateClass = DaisySceneDelegate.class;
    return cfg;
}
@end

int main(int argc, char **argv) {
    @autoreleasepool {
#ifdef DAISY_IOS_DIAGNOSTICS
        daisy_logs_start();
#endif
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(DaisyAppDelegate.class));
    }
}
