/* What the player sees of the library (ios/Library.h): the shelf with the chosen game over the whole screen, a page for each
 * game, adding one, and Transplant's own settings. All of it works by touch, controller and keyboard (ios/PadMenu.h). What
 * is not written yet says so where it stands, and changes nothing. */
#import "Library.h"
#import "MacControls.h"
#import "TouchController.h"
#import "Launcher.h"
#import "GameSign.h"
#import "Engine.h"
#import "Nearby.h"
#import "GameSource.h"
#import "Saves.h"
#import "Mods.h"
#import "ModsUI.h"
#include "PerfMonitor.h"
#import "LaunchOptions.h"
#import "PadMenu.h"
#import "Glass.h"
#import "ControlsUI.h"
#import "Diagnostics.h"
#import "../runtime/Background.h"
#import <PhotosUI/PhotosUI.h>
#import <CoreImage/CoreImage.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#include <stdatomic.h>
#include <unistd.h>
#undef mainBundle

static NSString *const packageEnding = @"transplant", *const engineEnding = @"transplantengine", *const samplesKey = @"DaisySampleGames", *const chosenKey = @"DaisyChosenGame", *const nextKey = @"DaisyNextGame",
    *const guideKey = @"DaisyGuide", *const firstKey = @"DaisyFirstGameShown", *const networkKey = @"DaisyNetworkTold";     // guide: 1 is at the steps, 2 is over
static NSFileManager *fm(void) { return NSFileManager.defaultManager; }
static NSUserDefaults *prefs(void) { return NSUserDefaults.standardUserDefaults; }
static NSURL *documents(void) { return [fm() URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject; }
static NSString *sizeText(unsigned long long n) { return [NSByteCountFormatter stringFromByteCount:(long long)n countStyle:NSByteCountFormatterCountStyleFile]; }
static NSString *device(void) { return TARGET_OS_MACCATALYST ? @"Mac" : UIDevice.currentDevice.model; }
static BOOL canReopen(void);
@class DaisyGame;
static void openGuide(UIViewController *over, BOOL steps);
static void showFirstGame(UIViewController *over, DaisyGame *game, dispatch_block_t play);
static BOOL unsignedApp(void) { return daisy_sign_team() && !daisy_sign_name(); }          // it needs a certificate and has none
static UIFont *heavy(CGFloat size) { return [UIFont systemFontOfSize:size weight:UIFontWeightBlack width:UIFontWidthExpanded]; }
static NSArray<NSURL *> *inDocuments(NSArray<NSString *> *endings) {
    NSMutableArray *found = [NSMutableArray array];
    for (NSURL *u in [fm() contentsOfDirectoryAtURL:documents() includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:nil])
        if ([endings containsObject:u.pathExtension.lowercaseString]) [found addObject:u];
    return [found sortedArrayUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) { return [a.lastPathComponent localizedStandardCompare:b.lastPathComponent]; }];
}
static DaisySyncIs syncIs(DaisyGame *g) { return g.sample ? SyncAlone : [DaisySync.shared statusOf:g.ident].is; }
static NSString *stateText(DaisyGame *g) {
    BOOL here = [g.ident isEqual:daisy_running()] && !daisy_running_ended();
    if (here) return @"Paused where you left it";
    if (g.state == GameReady && syncIs(g) == SyncSplit) return [NSString stringWithFormat:@"Played here and on %@. Choose which saves to go on with", [DaisySync.shared statusOf:g.ident].name];
    if (g.state == GameReady && (syncIs(g) == SyncComing || syncIs(g) == SyncWaiting)) return [@"Newer saves on " stringByAppendingString:[DaisySync.shared statusOf:g.ident].name];
    switch (g.state) {
        case GameNeedsUpdate: return @"Made for another version of Transplant";
        case GameNeedsFiles: return @"Add its game files to play";
        case GameDriveAway: return g.place ? [NSString stringWithFormat:@"Connect %@ to play", g.place] : [NSString stringWithFormat:@"%@ is no longer where it was", g.zip ?: @"The game zip"];
        case GameReady: break;
    }
    if (!g.ready && unsignedApp()) return @"Needs your signing certificate";
    if (!g.played) return @"Ready to play";
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateStyle = NSDateFormatterMediumStyle;
    f.timeStyle = NSDateFormatterNoStyle;
    f.doesRelativeDateFormatting = YES;
    NSString *day = [f stringFromDate:g.played];
    return [@"Last played " stringByAppendingString:[NSCalendar.currentCalendar isDateInToday:g.played] || [NSCalendar.currentCalendar isDateInYesterday:g.played] ? day.localizedLowercaseString : day];
}
static NSString *playText(DaisyGame *g) {
    if ([g.ident isEqual:daisy_running()] && !daisy_running_ended()) return @"Resume";
    if (g.state == GameNeedsUpdate) return @"Update";
    if (g.state == GameNeedsFiles) return @"Add Game Files";
    if (g.state == GameDriveAway) return @"Find Files";
    return !g.ready && unsignedApp() ? @"Add Certificate" : @"Play";
}
static NSString *chipText(DaisyGame *g) {
    if ([g.ident isEqual:daisy_running()] && !daisy_running_ended()) return @"Paused";
    if (syncIs(g) == SyncSplit) return @"Choose saves";
    return g.state == GameNeedsUpdate ? @"Update" : g.state == GameNeedsFiles ? @"Needs files" : g.state == GameDriveAway ? @"Not connected" : !g.ready && unsignedApp() ? @"Certificate" : nil;
}

// ---------------------------------------------------------------- work that takes a moment

@interface DaisyWorking : UIViewController <DaisyPadMenu>
@end
@implementation DaisyWorking { NSString *_what; UILabel *_say; UIProgressView *_bar; UIButton *_cancel; @public atomic_bool _stop; }
+ (DaisyWorking *)on:(NSString *)what {
    DaisyWorking *w = [DaisyWorking new];
    w->_what = what;
    w.modalPresentationStyle = UIModalPresentationOverFullScreen;
    w.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    return w;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0 alpha:.2];
    self.view.accessibilityViewIsModal = YES;
    UIVisualEffectView *card = daisy_glass_card(32);
    UIActivityIndicatorView *spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    [spin startAnimating];
    UILabel *l = [UILabel new];
    l.text = _what;
    l.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    l.numberOfLines = 0;
    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[spin, l]];
    top.spacing = 14;
    _say = [UILabel new];
    _say.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _say.textColor = UIColor.secondaryLabelColor;
    _say.numberOfLines = 0;
    _bar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    [_bar.widthAnchor constraintGreaterThanOrEqualToConstant:260].active = YES;
    __weak typeof(self) weak = self;
    UIButtonConfiguration *cancel = UIButtonConfiguration.tintedButtonConfiguration;
    cancel.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    cancel.buttonSize = UIButtonConfigurationSizeLarge;
    cancel.baseForegroundColor = cancel.baseBackgroundColor = UIColor.labelColor;
    _cancel = [UIButton buttonWithConfiguration:cancel primaryAction:[UIAction actionWithTitle:@"Cancel" image:nil identifier:nil handler:^(UIAction *x) { (void)x; [weak cancel]; }]];
    UIStackView *s = [[UIStackView alloc] initWithArrangedSubviews:@[top, _bar, _say, _cancel]];
    s.axis = UILayoutConstraintAxisVertical;
    s.spacing = 12;
    _bar.hidden = _say.hidden = _cancel.hidden = YES;
    [self.view addSubview:card];
    [card.contentView addSubview:s];
    card.translatesAutoresizingMaskIntoConstraints = s.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [card.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor], [card.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [card.widthAnchor constraintLessThanOrEqualToAnchor:self.view.widthAnchor constant:-48], [card.widthAnchor constraintLessThanOrEqualToConstant:420],
        [s.topAnchor constraintEqualToAnchor:card.topAnchor constant:22], [s.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-22],
        [s.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:24], [s.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-28]]];
}
- (void)step:(NSString *)step done:(unsigned long long)done of:(unsigned long long)total {
    _bar.hidden = _say.hidden = _cancel.hidden = NO;
    _bar.progress = total ? (float)((double)done / (double)total) : 0;
    _say.text = [NSString stringWithFormat:@"%@\n%@ of %@", step, sizeText(done), sizeText(total)];
}
- (void)cancel { atomic_store(&_stop, true); _cancel.enabled = NO; }
- (void)padPress:(DaisyPress)press { if (press == PressB && !_cancel.hidden) [self cancel]; }
@end
/* Runs work away from the main queue with a note of what it is. Work that takes longer says how far it is, and can be cancelled then. */
static void steps(UIViewController *over, NSString *what, NSError *(^work)(DaisyProgress progress), void (^then)(NSError *e)) {
    DaisyWorking *note = [DaisyWorking on:what];
    [over presentViewController:note animated:YES completion:^{
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            __block CFAbsoluteTime said = CFAbsoluteTimeGetCurrent();
            NSError *e = work(^BOOL(NSString *step, unsigned long long done, unsigned long long total) {
                if (CFAbsoluteTimeGetCurrent() - said > .1) {
                    said = CFAbsoluteTimeGetCurrent();
                    dispatch_async(dispatch_get_main_queue(), ^{ [note step:step done:done of:total]; });
                }
                return !atomic_load(&note->_stop);
            });
            dispatch_async(dispatch_get_main_queue(), ^{ [over dismissViewControllerAnimated:YES completion:^{ then(e); }]; });
        });
    }];
}
static BOOL stopped(NSError *e) { return [e.domain isEqual:@"DaisyImport"] && e.code == NSUserCancelledError; }
/* The same, and says what went wrong. */
static void during(UIViewController *over, NSString *what, NSError *(^work)(void), void (^then)(BOOL ok)) {
    steps(over, what, ^NSError *(DaisyProgress p) { (void)p; return work(); }, ^(NSError *e) {
        if (then) then(!e);
        if (e) daisy_tell(over, @"That did not work", e.localizedDescription);
    });
}
/* With the file in reach, and downloaded if it is still in iCloud. */
static NSError *reading(NSURL *file, NSError *(^work)(NSURL *)) {
    __block NSError *e = nil;
    NSError *coordination = nil;
    BOOL scoped = [file startAccessingSecurityScopedResource];
    [[NSFileCoordinator new] coordinateReadingItemAtURL:file options:NSFileCoordinatorReadingWithoutChanges error:&coordination byAccessor:^(NSURL *u) { e = work(u); }];
    if (scoped) [file stopAccessingSecurityScopedResource];
    return coordination ?: e;
}
/* What was added is no longer needed in Documents. The person decides. */
static void offerToDelete(UIViewController *over, NSURL *file, NSString *title, NSString *message, dispatch_block_t then) {
    if (![file.URLByDeletingLastPathComponent.URLByResolvingSymlinksInPath.path isEqual:documents().URLByResolvingSymlinksInPath.path]) {
        daisy_ask(over, title, message, @[[DaisyAnswer named:@"OK" kind:AnswerPlain does:then]]);
        return;
    }
    daisy_ask(over, title, [NSString stringWithFormat:@"%@\n\nTransplant no longer needs %@.", message, file.lastPathComponent], @[
        [DaisyAnswer named:@"Keep File" kind:AnswerCancel does:then],
        [DaisyAnswer named:@"Delete File" kind:AnswerRemoves does:^{ [fm() removeItemAtURL:file error:nil]; if (then) then(); }]]);
}
static void addCertificate(UIViewController *over, NSURL *file, dispatch_block_t then) {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Certificate password" message:[NSString stringWithFormat:@"The one that was set when %@ was exported.", file.lastPathComponent] preferredStyle:UIAlertControllerStyleAlert];
    a.overrideUserInterfaceStyle = over.traitCollection.userInterfaceStyle;
    [a addTextFieldWithConfigurationHandler:^(UITextField *f) { f.secureTextEntry = YES; f.placeholder = @"Password"; }];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *weak = a;
    UIAlertAction *add = [UIAlertAction actionWithTitle:@"Add" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        (void)x;
        NSString *password = weak.textFields.firstObject.text;
        during(over, @"Adding the certificate", ^NSError *{
            return reading(file, ^NSError *(NSURL *u) {
                NSError *e = nil;
                NSData *d = [NSData dataWithContentsOfURL:u options:0 error:&e];
                if (!d || !daisy_sign_keep(d, password, &e)) return e;
                daisy_engine_check();
                return (NSError *)nil;
            });
        }, ^(BOOL ok) { if (ok) offerToDelete(over, file, @"Certificate added", @"Transplant signs your games with it. It stays on this device.", then); });
    }];
    [a addAction:add];
    a.preferredAction = add;
    [over presentViewController:a animated:YES completion:nil];
}
/* A file that the person chooses. The picker holds the one it tells only weakly. */
@interface DaisyPicked : NSObject <UIDocumentPickerDelegate>
@property(nonatomic, copy) void (^got)(NSURL *file);
@end
@implementation DaisyPicked
- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)picker;
    NSURL *u = urls.firstObject;
    void (^got)(NSURL *) = _got;
    if (u) dispatch_async(dispatch_get_main_queue(), ^{ got(u); });
}
@end
static void pickFile(UIViewController *over, NSArray<UTType *> *types, void (^got)(NSURL *file)) {
    static const char pickedKey;
    UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:NO];
    DaisyPicked *d = [DaisyPicked new];
    d.got = got;
    p.delegate = d;
    objc_setAssociatedObject(p, &pickedKey, d, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [over presentViewController:p animated:YES completion:nil];
}
/* The links that open this app. A second one beside it, for tests, has its own (tools/build_library.py --name). */
static NSString *ownScheme(void) {
    NSArray *types = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleURLTypes"];
    return [[types.firstObject objectForKey:@"CFBundleURLSchemes"] firstObject] ?: @"transplant-library";
}
/* SideStore, alone or inside LiveContainer, gives other apps its certificate when the player agrees there: it puts the .p12 and
 * its password into the link it is given and opens that. daisy_library_link gets it. The link holds a key, so it is never logged,
 * and one that was not asked for in the last ten minutes is not taken: any app can open it. */
static NSString *const askedKey = @"DaisyAskedSideStore";
static dispatch_block_t sideStoreThen;
static void askSideStore(UIViewController *over, dispatch_block_t then) {
    NSString *back = [ownScheme() stringByAppendingString:@"://certificate?data=$(BASE64_CERT)&password=$(PASSWORD)"];
    NSURL *ask = [NSURL URLWithString:[@"sidestore://certificate?callback_template=" stringByAppendingString:
        [back stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet]]];
    [prefs() setObject:NSDate.date forKey:askedKey];        // iOS can end this app while SideStore is in front
    sideStoreThen = then;
    __weak UIViewController *weak = over;
    [UIApplication.sharedApplication openURL:ask options:@{} completionHandler:^(BOOL taken) {
        fprintf(stderr, "Transplant signing: SideStore %s\n", taken ? "was asked for its certificate" : "is not on this device");
        if (taken) return;
        [prefs() removeObjectForKey:askedKey];
        sideStoreThen = nil;
        if (weak) daisy_tell(weak, @"SideStore did not open", @"It is not on this device. In the tool that installed Transplant, export your certificate as a file that ends in .p12, then choose that file here. SideInstaller has Export on its Certificates page.");
    }];
}

static BOOL expired(void) { NSDate *until = daisy_sign_until(); return daisy_sign_name() && until && until.timeIntervalSinceNow < 0; }
/* Everything that can be done about the certificate. from: the row or button it was asked with. */
static void askCertificate(UIViewController *over, UIView *from, dispatch_block_t then) {
    __weak UIViewController *weak = over;
    NSString *who = daisy_sign_name(), *team = daisy_sign_team();
    NSURL *found = inDocuments(@[@"p12", @"pfx"]).firstObject;
    NSMutableArray *answers = [NSMutableArray array];
    if (found) [answers addObject:[DaisyAnswer named:[@"Use " stringByAppendingString:found.lastPathComponent] kind:AnswerPlain does:^{ if (weak) addCertificate(weak, found, then); }]];
    if (canReopen()) [answers addObject:[DaisyAnswer named:@"Get from SideStore" kind:AnswerPlain does:^{ if (weak) askSideStore(weak, then); }]];
    [answers addObject:[DaisyAnswer named:who || found ? @"Choose Another File" : @"Choose a File" kind:AnswerPlain does:^{
        if (weak) pickFile(weak, @[[UTType typeWithFilenameExtension:@"p12"] ?: UTTypeData, UTTypePKCS12], ^(NSURL *u) { if (weak) addCertificate(weak, u, then); }); }]];
    if (who) [answers addObject:[DaisyAnswer named:@"Remove Certificate" kind:AnswerRemoves does:^{ daisy_sign_forget(); if (then) then(); }]];
    [answers addObject:[DaisyAnswer named:@"Cancel" kind:AnswerCancel does:nil]];
    daisy_choose(over, from, who ?: @"Add your signing certificate", [NSString stringWithFormat:@"Apple lets a game run only when it is signed. Use the certificate that Transplant was installed with%@. SideStore can hand it over. Other tools export it as a file that ends in .p12 and has a password.",
        team ? [NSString stringWithFormat:@", for team %@", team] : @""], answers);
}

// ---------------------------------------------------------------- lists

/* Sections of rows: @[title, @[row, …], note]. */
@interface DaisyRow : NSObject
@property(nonatomic) NSString *title, *detail, *symbol;
@property(nonatomic) UIView *control, *view;        /* view: instead of everything else */
@property(nonatomic) BOOL more, later, removes, strong, locked;     /* leads on; is not written yet; takes something away; the thing to do here; not while the game runs */
@property(nonatomic, copy) void (^does)(void);
@end
@implementation DaisyRow
+ (DaisyRow *)named:(NSString *)title detail:(NSString *)detail symbol:(NSString *)symbol does:(void (^)(void))does {
    DaisyRow *r = [DaisyRow new];
    r.title = title;
    r.detail = detail;
    r.symbol = symbol;
    r.does = does;
    return r;
}
@end
@interface DaisyRows : DaisyPadTable
@property(nonatomic) NSArray<NSArray *> *groups;
@property(nonatomic) UIColor *ink;                  /* text on a coloured page; nil on the system's own background */
@property(nonatomic, copy) void (^scrolled)(CGFloat y); /* how far from its top */
- (UIView *)from;                                   /* the row that was chosen last, for a menu to open from */
@end
@implementation DaisyRows { NSIndexPath *_last; }
- (UIView *)from { return _last && _last.section < self.tableView.numberOfSections && _last.row < [self.tableView numberOfRowsInSection:_last.section] ? [self.tableView cellForRowAtIndexPath:_last] : nil; }
- (void)scrollViewDidScroll:(UIScrollView *)v { if (_scrolled) _scrolled(v.contentOffset.y + v.adjustedContentInset.top); }
- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
    if (_ink) { self.view.backgroundColor = UIColor.clearColor; self.view.tintColor = _ink; }
}
- (void)setGroups:(NSArray<NSArray *> *)groups { _groups = groups; [self.tableView reloadData]; self.at = self.at; }
- (DaisyRow *)row:(NSIndexPath *)at { return _groups[(NSUInteger)at.section][1][(NSUInteger)at.row]; }
- (void)later:(DaisyRow *)r why:(NSString *)why {
    __weak typeof(self) weak = self;
    r.later = YES;
    r.does = ^{ daisy_tell(weak, [r.title stringByAppendingString:@" is not ready yet"], why); };
}
- (void)done:(SEL)action { self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:action]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)t { (void)t; return (NSInteger)_groups.count; }
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s { (void)t; return (NSInteger)[_groups[(NSUInteger)s][1] count]; }
- (NSString *)words:(NSUInteger)i section:(NSInteger)s { NSString *w = _groups[(NSUInteger)s].count > i ? _groups[(NSUInteger)s][i] : nil; return w.length ? w : nil; }
- (NSString *)tableView:(UITableView *)t titleForHeaderInSection:(NSInteger)s { (void)t; return [self words:0 section:s]; }
- (NSString *)tableView:(UITableView *)t titleForFooterInSection:(NSInteger)s { (void)t; return [self words:2 section:s]; }
- (void)tableView:(UITableView *)t willDisplayHeaderView:(UIView *)v forSection:(NSInteger)s { (void)t; (void)s; if (_ink) ((UITableViewHeaderFooterView *)v).textLabel.textColor = [_ink colorWithAlphaComponent:.8]; }
- (void)tableView:(UITableView *)t willDisplayFooterView:(UIView *)v forSection:(NSInteger)s { (void)t; (void)s; if (_ink) ((UITableViewHeaderFooterView *)v).textLabel.textColor = [_ink colorWithAlphaComponent:.8]; }
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)at {
    (void)t;
    DaisyRow *r = [self row:at];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    if (r.view) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        r.view.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:r.view];
        [NSLayoutConstraint activateConstraints:@[[r.view.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor], [r.view.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor],
            [r.view.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor], [r.view.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor]]];
        return cell;
    }
    UIListContentConfiguration *c = r.detail.length > 26 || self.traitCollection.preferredContentSizeCategory >= UIContentSizeCategoryAccessibilityMedium
        ? UIListContentConfiguration.subtitleCellConfiguration : UIListContentConfiguration.valueCellConfiguration;
    c.text = r.title;
    c.secondaryText = r.later ? @"Not ready yet" : r.detail;
    c.image = r.symbol ? [UIImage systemImageNamed:r.symbol] : nil;
    c.imageProperties.reservedLayoutSize = CGSizeMake(28, 0);
    if (r.control) { c.textProperties.numberOfLines = 1; c.textProperties.adjustsFontSizeToFitWidth = YES; c.textProperties.minimumScaleFactor = .7; }
    UIColor *text = _ink ?: UIColor.labelColor, *quiet = _ink ? [_ink colorWithAlphaComponent:.72] : UIColor.secondaryLabelColor;
    c.textProperties.color = r.removes ? (_ink ? text : UIColor.systemRedColor) : r.strong && !_ink ? UIColor.tintColor : text;
    c.secondaryTextProperties.color = quiet;
    c.imageProperties.tintColor = r.removes && !_ink ? UIColor.systemRedColor : _ink ?: UIColor.tintColor;
    if (r.later || r.locked) { c.textProperties.color = quiet; c.imageProperties.tintColor = quiet; }
    cell.contentConfiguration = c;
    cell.accessoryView = r.control;
    if (r.locked) {
        UIImageView *lock = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"lock.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithScale:UIImageSymbolScaleSmall]]];
        lock.tintColor = quiet;
        cell.accessoryView = lock;
        cell.accessibilityHint = @"Locked while the game is running";
    }
    cell.accessoryType = r.more ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
    cell.selectionStyle = r.does ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    if (r.does) cell.accessibilityTraits = UIAccessibilityTraitButton;
    if (_ink) {
        UIBackgroundConfiguration *b = UIBackgroundConfiguration.listGroupedCellConfiguration;
        b.backgroundColor = [_ink colorWithAlphaComponent:.10];
        cell.backgroundConfiguration = b;
    }
    return cell;
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)at {
    [t deselectRowAtIndexPath:at animated:YES];
    _last = at;
    void (^does)(void) = [self row:at].does;
    if (does) does();
}
@end
/* A sheet that is swiped away was closed too. */
@interface DaisySheetEnd : NSObject <UIAdaptivePresentationControllerDelegate>
@property(nonatomic, copy) dispatch_block_t closed;
@end
@implementation DaisySheetEnd
- (void)presentationControllerDidDismiss:(UIPresentationController *)c { (void)c; if (_closed) _closed(); }
@end
static UINavigationController *sheetOf(UIViewController *list, BOOL small) {
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:list];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    UISheetPresentationController *s = nav.sheetPresentationController;
    if (small) s.detents = @[UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent];
    s.prefersGrabberVisible = small;
    return nav;
}
/* closed: a list whose changes show on the page under it. */
static void sheetThen(UIViewController *over, UIViewController *list, dispatch_block_t closed) {
    static const char endKey;
    __weak UIViewController *weak = over;
    list.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone primaryAction:[UIAction actionWithHandler:^(UIAction *x) {
        (void)x; [weak dismissViewControllerAnimated:YES completion:closed]; }]];
    UINavigationController *nav = sheetOf(list, YES);
    DaisySheetEnd *end = [DaisySheetEnd new];
    end.closed = closed;
    nav.presentationController.delegate = end;
    objc_setAssociatedObject(nav, &endKey, end, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [over presentViewController:nav animated:YES completion:nil];
}
static void sheet(UIViewController *over, DaisyRows *list) { [over presentViewController:sheetOf(list, NO) animated:YES completion:nil]; }

// ---------------------------------------------------------------- the person's other devices (ios/Nearby.h, ios/SyncLink.h)

static NSString *const coverCame = @"DaisyCoverCame";         /* or a name. object: whose */
static NSString *const syncOffKey = @"DaisySyncOff", *const sentAppKey = @"DaisySentApp", *const liveLogKey = @"DaisyLiveLog";
/* The IPA of Transplant that a Mac sent last. It stays in Documents, where the person and their tools find it. */
static NSURL *sentApp(void) {
    NSString *name = [prefs() dictionaryForKey:sentAppKey][@"name"];
    NSURL *u = name.length ? [documents() URLByAppendingPathComponent:name.lastPathComponent] : nil;
    return [u checkResourceIsReachableAndReturnError:nil] ? u : nil;
}
static NSError *keepApp(NSURL *file, NSString *name, NSString *sum) {
    NSString *old = [prefs() dictionaryForKey:sentAppKey][@"name"];
    NSURL *to = [documents() URLByAppendingPathComponent:name];
    for (int i = 2; ![name isEqual:old] && [to checkResourceIsReachableAndReturnError:nil]; i++)       // one that the person put there stays
        to = [documents() URLByAppendingPathComponent:[NSString stringWithFormat:@"%@ %d.%@", name.stringByDeletingPathExtension, i, name.pathExtension]];
    NSError *e = nil;
    NSURL *before = sentApp();
    if ([to.lastPathComponent isEqual:old]) [fm() removeItemAtURL:to error:nil];
    if (![fm() moveItemAtURL:file toURL:to error:&e]) return e;
    if (before && ![before.lastPathComponent isEqual:to.lastPathComponent]) [fm() removeItemAtURL:before error:nil];
    [prefs() setObject:@{@"name": to.lastPathComponent, @"sum": sum} forKey:sentAppKey];
    fprintf(stderr, "Transplant library: %s came from a Mac\n", to.lastPathComponent.UTF8String);
    return nil;
}
/* Hands an IPA to the tool that installs it: SideStore and others are in the share sheet. */
static void install(UIViewController *over, UIView *from, NSURL *ipa) {
    if (!over || !ipa) return;
    UIActivityViewController *a = [[UIActivityViewController alloc] initWithActivityItems:@[ipa] applicationActivities:nil];
    UIPopoverPresentationController *p = a.popoverPresentationController;
    p.sourceView = from ?: over.view.window ?: over.view;
    p.sourceRect = from ? from.bounds : CGRectMake(CGRectGetMidX(p.sourceView.bounds), CGRectGetMidY(p.sourceView.bounds), 1, 1);
    if (!from) p.permittedArrowDirections = 0;              // in the middle: beside a whole page there is no room for it
    [over presentViewController:a animated:YES completion:nil];
}
static DaisyGame *gameNamed(NSString *ident) { for (DaisyGame *g in daisy_games(NO)) if ([g.ident isEqual:ident]) return g; return nil; }
/* UI only. The shelf already has the pictures. Reading the library from disk also
 * checks every game's signature, which must stay out of progress notifications. */
static NSArray<DaisyGame *> *shelfGames(void);
/* The sum of the package that a Mac sent, in the game's folder: another package takes it away with the rest. */
static NSURL *sentPackage(DaisyGame *g) { return [g.folder URLByAppendingPathComponent:@"TransplantSent.txt"]; }
/* Tells syncing which games are here and which one is open. It looks at what they wrote since. */
static void syncGames(void) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [DaisySync.shared setGames:daisy_sync_games()]; });
}
static BOOL canReopen(void);
static void reopen(DaisyGame *next);
static UIViewController *shelfOnTop(void);
/* Whether everything on the screen can go for a moment: nothing asks, works or is typed into. */
static BOOL atRest(void);
/* The update that is here takes over with a new start of the app. Not while a game is open, or a file or a save is on its way: it
 * looks again until none is. */
static NSString *engineHolds(void) {
    if (!daisy_engine_waits()) return nil;
    if (daisy_running() && !daisy_running_ended()) return [NSString stringWithFormat:@"Close %@ there, and Transplant starts again with its update", gameNamed(daisy_running()).name ?: @"the game"];
    return UIApplication.sharedApplication.applicationState != UIApplicationStateActive || !atRest() ? @"Go back to the library there, and Transplant starts again with its update" :
        canReopen() ? nil : @"Close Transplant there and open it again. The update runs from then on";
}
static void renewEngine(void) {
    static BOOL looks, asked;
    DaisyNearby *n = DaisyNearby.shared;
    if (!daisy_engine_waits()) return;
    BOOL quiet = !n.coming && !n.meeting && !(n.out && !n.out.over);
    for (DaisyGame *g in shelfGames()) if (syncIs(g) == SyncSending || syncIs(g) == SyncComing) quiet = NO;
    if (looks && quiet && !engineHolds()) { fprintf(stderr, "Transplant engine: starting again\n"); reopen(nil); return; }
    if (looks && quiet && !asked && !canReopen() && atRest() && !(daisy_running() && !daisy_running_ended())) {
        asked = YES;
        UIViewController *over = shelfOnTop();
        if (over) daisy_ask(over, @"Transplant has an update", @"Transplant closes now. Open it again, and the update runs. Your games and saves stay as they are.", @[
            [DaisyAnswer named:@"Not Now" kind:AnswerCancel does:nil], [DaisyAnswer named:@"Close Transplant" kind:AnswerPlain does:^{ reopen(nil); }]]);
    }
    if (looks) return;
    looks = YES;                                            // the Mac hears first that the update is here
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ renewEngine(); looks = NO; renewEngine(); });
}
/* What this device says to the others, once. */
static DaisyNearby *nearby(void) {
    DaisyNearby *n = DaisyNearby.shared;
    if (n.take) return n;
    NSString *name = UIDevice.currentDevice.name, *plain = UIDevice.currentDevice.model;
    NSString *own = [prefs() stringForKey:@"DaisyNearbyTag"];
    if (!own) [prefs() setObject:own = [NSString stringWithFormat:@"%04X", arc4random_uniform(0x10000)] forKey:@"DaisyNearbyTag"];
    n.name = [name isEqual:plain] || !name.length ? [NSString stringWithFormat:@"%@ %@", plain, own] : name.length > 60 ? [name substringToIndex:60] : name;    // iOS keeps the real name to itself
    n.model = plain;
    n.logFolder = [documents() URLByAppendingPathComponent:@"DAISY Logs" isDirectory:YES];
    n.logs = [prefs() boolForKey:liveLogKey];
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil usingBlock:^(NSNotification *x) { (void)x; [DaisyNearby.shared listen]; }];    // iOS closes what listens in the background
    /* A look at another app does not cut a transfer off: iOS gives it about half a minute. */
    __block UIBackgroundTaskIdentifier longer = UIBackgroundTaskInvalid;
    dispatch_block_t enough = ^{ if (longer != UIBackgroundTaskInvalid) [UIApplication.sharedApplication endBackgroundTask:longer]; longer = UIBackgroundTaskInvalid; };
    [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *x) {
        (void)x;
        if (DaisyNearby.shared.what && longer == UIBackgroundTaskInvalid) longer = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"Receiving" expirationHandler:enough];
    }];
    [nc addObserverForName:DaisyNearbyChanged object:nil queue:nil usingBlock:^(NSNotification *x) { (void)x; if (!DaisyNearby.shared.what) enough(); }];
    n.refuse = ^NSString *(NSDictionary *what) {
        if ([what[@"kind"] isEqual:@"app"]) return nil;
        if ([what[@"kind"] isEqual:@"engine"]) return !daisy_engine_can() ? @"This Transplant cannot be updated like this. Install the new app." :
            unsignedApp() ? @"Add your signing certificate on the device first, then send again. Transplant signs its update with it." : nil;
        NSString *ident = what[@"game"];
        DaisyGame *g = gameNamed(ident);
        if ([ident isEqual:daisy_running()] && !daisy_running_ended()) return [NSString stringWithFormat:@"%@ is being played. Close it on this device first.", g.name ?: @"The game"];
        if (what[@"abi"] && [what[@"kind"] isEqual:@"game"] && !daisy_library_accepts(what[@"abi"]))
            return @"This game was made for another version of Transplant. Update Transplant on both, then make the game again on your Mac.";
        if ([what[@"kind"] isEqual:@"files"] && !g) return @"Send the game before its files.";
        if ([what[@"kind"] isEqual:@"files"] && daisy_files_busy()) return [NSString stringWithFormat:@"%@ is waiting there and reads its files from a zip. Close it on this device first.", gameNamed(daisy_running()).name ?: @"A game"];
        if ([what[@"kind"] isEqual:@"files"] && !g.external) return [g.name stringByAppendingString:@" has its files inside already."];
        return nil;
    };
    n.already = ^BOOL(NSDictionary *what) {
        if ([what[@"kind"] isEqual:@"app"]) return sentApp() && [[prefs() dictionaryForKey:sentAppKey][@"sum"] isEqual:what[@"sha256"]];
        if ([what[@"kind"] isEqual:@"engine"]) return daisy_engine_has(what[@"sha256"]);
        DaisyGame *g = gameNamed(what[@"game"]);
        if ([what[@"kind"] isEqual:@"game"]) return g && [[NSString stringWithContentsOfURL:sentPackage(g) encoding:NSUTF8StringEncoding error:nil] isEqual:what[@"sha256"]];
        return [what[@"kind"] isEqual:@"files"] && g && daisy_game_has(g, what[@"sha256"]);
    };
    n.stock = ^{ return daisy_library_stock(); };
    n.about = ^{
        NSMutableDictionary *me = [daisy_engine_about() mutableCopy];
        if (daisy_engine_waits()) me[@"holds"] = engineHolds() ?: @"";
        return me;
    };
    n.covers = ^{ return daisy_covers(); };
    n.cover = ^(NSString *ident) { return daisy_cover_data(ident); };
    n.takeCover = ^BOOL(NSString *ident, NSData *data, long long at) {
        if (!daisy_cover_take(ident, data, at)) return NO;
        fprintf(stderr, "Transplant library: %s for %s from another device\n", data ? "a cover" : "no cover", ident.UTF8String);
        dispatch_async(dispatch_get_main_queue(), ^{ [NSNotificationCenter.defaultCenter postNotificationName:coverCame object:ident]; });
        return YES;
    };
    n.names = ^{ return daisy_names(); };
    n.takeName = ^BOOL(NSString *ident, NSString *name, long long at) {
        if (!daisy_name_take(ident, name, at)) return NO;
        fprintf(stderr, "Transplant library: a name for %s from another device\n", ident.UTF8String);
        dispatch_async(dispatch_get_main_queue(), ^{ [NSNotificationCenter.defaultCenter postNotificationName:coverCame object:ident]; });
        return YES;
    };
    n.find = ^NSArray<NSURL *> *(NSDictionary *what) { return [what[@"kind"] isEqual:@"files"] ? daisy_zips_of([what[@"size"] unsignedLongLongValue]) : nil; };
    n.take = ^NSError *(NSDictionary *what, NSURL *file, void (^news)(unsigned long long, unsigned long long)) {
        NSError *e = nil;
        if ([what[@"kind"] isEqual:@"app"]) return keepApp(file, what[@"name"], what[@"sha256"]);
        if ([what[@"kind"] isEqual:@"engine"]) {
            BOOL ok = daisy_engine_take(file, what[@"sha256"], &e);
            if (ok) dispatch_async(dispatch_get_main_queue(), ^{ renewEngine(); });
            return ok ? nil : e;
        }
        if ([what[@"kind"] isEqual:@"files"]) return daisy_game_give(gameNamed(what[@"game"]), file, what[@"name"], what[@"sha256"], news, &e) ? nil : e;
        NSURL *named = [file.URLByDeletingLastPathComponent URLByAppendingPathComponent:what[@"name"]];     // messages say the name
        [fm() removeItemAtURL:named error:nil];
        NSString *ident = nil;
        BOOL ok = [fm() moveItemAtURL:file toURL:named error:&e] && daisy_game_add(named, &ident, &e);
        if (!ok) [fm() moveItemAtURL:named toURL:file error:nil];       // kept for another try
        [fm() removeItemAtURL:named error:nil];
        DaisyGame *g = ok ? gameNamed(ident) : nil;
        if (g) dispatch_async(dispatch_get_main_queue(), ^{ [nearby() coversChanged]; });      // its cover comes right behind it
        if (g) [what[@"sha256"] writeToURL:sentPackage(g) atomically:YES encoding:NSUTF8StringEncoding error:nil];
        if (ok) dispatch_async(dispatch_get_main_queue(), ^{ [prefs() setObject:ident forKey:chosenKey]; });
        return ok ? nil : e;
    };
    DaisySync *s = DaisySync.shared;
    [s startAs:n.ident called:n.name notes:[[fm() URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"Synced Saves" isDirectory:YES]
        backups:^NSURL *(NSString *ident) { (void)ident; return daisy_backups_folder(); }];
    s.off = [NSSet setWithArray:[prefs() stringArrayForKey:syncOffKey] ?: @[]];
    s.options = ^{ return daisy_options_all(); };
    s.takeOptions = ^(NSString *ident, NSString *line, long long at) {
        daisy_options_take(ident, line, at);
        dispatch_async(dispatch_get_main_queue(), ^{ [NSNotificationCenter.defaultCenter postNotificationName:DaisySyncChanged object:DaisySync.shared]; });
    };
    n.syncs = YES;
    [n recall];
    return n;
}
/* What a game takes: "2.1 GB", and with its zip on a drive "2.1 GB here, 6.4 GB on Travel Disk". */
static NSString *usesText(DaisyGame *g) {
    unsigned long long away = 0;
    NSString *drive = nil, *here = sizeText(daisy_game_uses(g, &away, &drive));
    return !drive ? here : away ? [NSString stringWithFormat:@"%@ here, %@ on %@", here, sizeText(away), drive] : [NSString stringWithFormat:@"%@ here, game files on %@", here, drive];
}
static NSString *leftText(double s) {
    if (s <= 0) return nil;
    if (s < 60) return s < 10 ? @"A few seconds left" : [NSString stringWithFormat:@"%d seconds left", (int)(s / 5 + 1) * 5];
    int m = (int)(s / 60 + .5);
    return m < 60 ? [NSString stringWithFormat:@"%d min left", m] : [NSString stringWithFormat:@"%d h %d min left", m / 60, m % 60];
}

/* What comes in from another device, or goes to one (sends): the picture, how far it is, how long it takes, and what became of it. On the shelf it is a card over
 * the picture, in a list it is a row. */
@interface DaisyArrival : UIView
@property(nonatomic, weak) UIViewController *over;
@property(nonatomic) BOOL card, sends;
- (void)show;                                               /* what there is now; hides itself when that is nothing */
@end
@implementation DaisyArrival {
    UIVisualEffectView *_glass;
    UIImageView *_picture;
    UILabel *_title, *_from, *_size, *_left, *_percent;
    UIProgressView *_bar;
    UIActivityIndicatorView *_spin;
    UIButton *_close, *_hold, *_install;
    UIStackView *_all, *_foot;
    NSString *_shown;                                       // whose picture it is
}
- (instancetype)initWithCard:(BOOL)card over:(UIViewController *)over {
    self = [super initWithFrame:CGRectZero];
    _card = card;
    _over = over;
    UILabel *(^label)(UIFontTextStyle, BOOL) = ^UILabel *(UIFontTextStyle style, BOOL quiet) {
        UILabel *l = [UILabel new];
        UIFont *f = [UIFont preferredFontForTextStyle:style];
        l.font = quiet ? [UIFont monospacedDigitSystemFontOfSize:f.pointSize weight:UIFontWeightRegular] : [UIFont systemFontOfSize:f.pointSize weight:UIFontWeightSemibold];
        l.textColor = quiet ? [UIColor.labelColor colorWithAlphaComponent:.72] : UIColor.labelColor;       // the system's second color is faint on glass
        return l;
    };
    _picture = [UIImageView new];
    _picture.contentMode = UIViewContentModeScaleAspectFill;
    _picture.clipsToBounds = YES;
    _picture.layer.cornerRadius = 9;
    _picture.layer.cornerCurve = kCACornerCurveContinuous;
    _title = label(UIFontTextStyleHeadline, NO);
    _from = label(UIFontTextStyleSubheadline, YES);
    _from.numberOfLines = 4;
    _percent = label(UIFontTextStyleTitle3, NO);
    _percent.font = [UIFont monospacedDigitSystemFontOfSize:_percent.font.pointSize weight:UIFontWeightBold];
    [_percent setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_percent setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    _size = label(UIFontTextStyleFootnote, YES);
    _left = label(UIFontTextStyleFootnote, YES);
    _left.textAlignment = NSTextAlignmentRight;
    [_left setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    _bar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _bar.layer.cornerRadius = 3;
    _bar.clipsToBounds = YES;
    _spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    __weak typeof(self) weak = self;
    UIButtonConfiguration *x = UIButtonConfiguration.plainButtonConfiguration;
    x.image = [UIImage systemImageNamed:@"xmark.circle.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightRegular]];
    x.baseForegroundColor = UIColor.secondaryLabelColor;
    x.contentInsets = NSDirectionalEdgeInsetsMake(8, 8, 8, 0);
    _close = [UIButton buttonWithConfiguration:x primaryAction:[UIAction actionWithHandler:^(UIAction *a) { (void)a; [weak close]; }]];
    [_close setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_close setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    x.contentInsets = NSDirectionalEdgeInsetsMake(8, 8, 8, 4);
    x.image = [UIImage systemImageNamed:@"pause.circle.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightRegular]];
    _hold = [UIButton buttonWithConfiguration:x primaryAction:[UIAction actionWithHandler:^(UIAction *a) { (void)a; [weak hold]; }]];
    [_hold setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_hold setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIButtonConfiguration *i = UIButtonConfiguration.filledButtonConfiguration;
    i.title = @"Install…";
    i.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    i.baseBackgroundColor = UIColor.labelColor;
    i.baseForegroundColor = UIColor.systemBackgroundColor;
    i.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *a) {       // glass would write in its own color
        NSMutableDictionary *m = [a mutableCopy];
        m[NSForegroundColorAttributeName] = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) { return t.userInterfaceStyle == UIUserInterfaceStyleDark ? UIColor.blackColor : UIColor.whiteColor; }];
        return m;
    };
    _install = [UIButton buttonWithConfiguration:i primaryAction:[UIAction actionWithHandler:^(UIAction *a) { (void)a; typeof(self) me = weak; install(me.over, me->_install, sentApp()); }]];
    UIStackView *words = [[UIStackView alloc] initWithArrangedSubviews:@[_title, _from]];
    words.axis = UILayoutConstraintAxisVertical;
    words.spacing = 2;
    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[_picture, words, _percent, _hold, _close]];
    top.spacing = 12;
    top.alignment = UIStackViewAlignmentCenter;
    [top setCustomSpacing:2 afterView:_percent];
    [top setCustomSpacing:0 afterView:_hold];
    _foot = [[UIStackView alloc] initWithArrangedSubviews:@[_spin, _size, _left]];
    _foot.spacing = 8;
    _all = [[UIStackView alloc] initWithArrangedSubviews:@[top, _bar, _foot, _install]];
    _all.axis = UILayoutConstraintAxisVertical;
    _all.spacing = 10;
    UIView *in = self;
    if (card) {
        _glass = daisy_glass_card(28);
        [self addSubview:_glass];
        in = _glass.contentView;
    }
    [in addSubview:_all];
    _all.translatesAutoresizingMaskIntoConstraints = NO;
    NSLayoutConstraint *foot = [_all.bottomAnchor constraintEqualToAnchor:in.bottomAnchor constant:-14];
    foot.priority = 999;
    [NSLayoutConstraint activateConstraints:@[[_all.topAnchor constraintEqualToAnchor:in.topAnchor constant:14], foot,
        [_all.leadingAnchor constraintEqualToAnchor:in.leadingAnchor constant:16], [_all.trailingAnchor constraintEqualToAnchor:in.trailingAnchor constant:-16],
        [_picture.widthAnchor constraintEqualToConstant:44], [_picture.heightAnchor constraintEqualToConstant:44], [_bar.heightAnchor constraintEqualToConstant:6]]];
    [self show];
    return self;
}
- (void)layoutSubviews { [super layoutSubviews]; _glass.frame = self.bounds; }
- (CGFloat)heightFor:(CGFloat)width { return ceil([_all systemLayoutSizeFittingSize:CGSizeMake(width - 32, 0) withHorizontalFittingPriority:UILayoutPriorityRequired verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height) + 28; }
- (void)close {
    DaisyNearby *n = nearby();
    if (_sends) {
        if (n.out.over) { [n clearOut]; return; }
        daisy_choose(_over, _close, [NSString stringWithFormat:@"Stop sending %@?", n.out.title], [NSString stringWithFormat:@"What %@ has already is kept there for a week, and sending again goes on from it.", n.out.peer[@"name"]], @[
            [DaisyAnswer named:@"Keep Sending" kind:AnswerCancel does:nil], [DaisyAnswer named:@"Stop" kind:AnswerRemoves does:^{ [nearby().out cancel]; }]]);
        return;
    }
    if (!n.what && !n.held) { [n clear]; return; }
    daisy_choose(_over, _close, [NSString stringWithFormat:@"Stop receiving %@?", _title.text], [NSString stringWithFormat:@"%@ is here already. Keep it, and sending again within a week goes on from there. To stop for a moment only, use Pause.", sizeText(n.done)], @[
        [DaisyAnswer named:@"Keep Receiving" kind:AnswerCancel does:nil],
        [DaisyAnswer named:@"Stop and Keep What Is Here" kind:AnswerPlain does:^{ [nearby() stop]; }],
        [DaisyAnswer named:@"Stop and Delete It" kind:AnswerRemoves does:^{ [nearby() discard]; }]]);
}
- (void)hold { DaisyNearby *n = nearby(); if (_sends) { if (n.out.is == OutPaused) [n.out resume]; else [n.out pause]; } else if (n.paused) [n resume]; else [n pause]; }
- (void)picture:(NSDictionary *)item mark:(NSString *)symbol {
    NSString *want = [NSString stringWithFormat:@"%@ %@ %@", item[@"game"], symbol, self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark ? @"dark" : @"light"];
    if ([want isEqual:_shown]) return;
    _shown = want;
    BOOL app = [item[@"kind"] isEqual:@"app"];
    UIImage *cover = nil;
    if (!app && !symbol) for (DaisyGame *g in shelfGames()) {
        if ([g.ident isEqual:item[@"game"]]) { cover = g.cover; break; }
    }
    _picture.backgroundColor = symbol ? UIColor.clearColor : [UIColor colorWithRed:.07 green:.30 blue:.25 alpha:1];
    _picture.tintColor = [symbol hasPrefix:@"check"] ? UIColor.systemGreenColor : [symbol hasPrefix:@"excl"] ? UIColor.systemOrangeColor : UIColor.whiteColor;
    _picture.contentMode = cover ? UIViewContentModeScaleAspectFill : UIViewContentModeCenter;
    _picture.image = symbol ? [UIImage systemImageNamed:symbol withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:32 weight:UIImageSymbolWeightSemibold]] : cover ?: daisy_mark(26, UIColor.whiteColor);
}
- (void)showOut {
    DaisySending *o = nearby().out;
    self.hidden = !o;
    if (!o) return;
    BOOL done = o.is == OutDone, failed = o.is == OutFailed, counts = !o.over && o.total && o.is != OutConnecting && o.is != OutPreparing;
    NSString *name = o.peer[@"name"];
    _title.text = o.title;
    _title.numberOfLines = o.over ? 2 : 1;
    _from.text = done ? [@"It is on " stringByAppendingString:name] : failed ? o.why ?: @"It was not sent." : o.is == OutWaiting && o.why ? o.why : [NSString stringWithFormat:o.of > 1 ? @"To %@, %d of %d" : @"To %@", name, o.part, o.of];
    [self picture:@{@"game": o.game ?: @"", @"kind": @"game"} mark:done ? @"checkmark.circle.fill" : failed ? @"exclamationmark.triangle.fill" : nil];
    double part = o.total ? MIN(1, (double)o.done / (double)o.total) : 0;
    _percent.hidden = !counts;
    _percent.text = [NSString stringWithFormat:@"%d%%", (int)(part * 100)];
    _bar.hidden = _foot.hidden = o.over;
    [_bar setProgress:counts ? (float)part : 1 animated:_bar.progress < part && !UIAccessibilityIsReduceMotionEnabled()];
    _bar.alpha = o.is == OutPaused || o.is == OutWaiting ? .55 : counts ? 1 : .35;
    BOOL spins = !o.over && o.is != OutSending && o.is != OutPaused;
    if (spins) [_spin startAnimating]; else [_spin stopAnimating];
    _spin.hidden = !spins;
    static NSString *const words[] = {[OutPreparing] = @"Preparing", [OutConnecting] = @"Connecting", [OutWaiting] = @"Waiting", [OutChecking] = @"Being checked there"};
    _size.text = o.is == OutSending || o.is == OutPaused ? [NSString stringWithFormat:o.is == OutPaused ? @"Paused at %@ of %@" : @"%@ of %@", sizeText(o.done), sizeText(o.total)] : o.over ? nil : words[o.is];
    _left.text = o.is == OutSending ? leftText(o.left) : nil;
    _install.hidden = YES;
    _hold.hidden = o.over || (o.is != OutSending && o.is != OutPaused && o.is != OutWaiting);
    BOOL paused = o.is == OutPaused;
    if (!_hold.accessibilityLabel || [_hold.accessibilityLabel isEqual:@"Resume"] != paused) {
        UIButtonConfiguration *h = _hold.configuration;
        h.image = [UIImage systemImageNamed:paused ? @"play.circle.fill" : @"pause.circle.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightRegular]];
        _hold.configuration = h;
    }
    _hold.accessibilityLabel = paused ? @"Resume" : @"Pause";
    _close.hidden = NO;
    _close.accessibilityLabel = o.over ? @"Close" : @"Stop sending";
    _bar.accessibilityLabel = _title.text;
}
- (void)show {
    if (_sends) { [self showOut]; return; }
    DaisyNearby *n = nearby();
    NSDictionary *item = n.item;
    self.hidden = !item;
    if (!item) return;
    BOOL busy = n.what != nil, app = [item[@"kind"] isEqual:@"app"], held = !busy && n.held, coming = busy && [n.step isEqual:@"Receiving"], counts = held || (busy && n.total > 0 && ![n.step isEqual:@"Next file"]);
    BOOL done = !busy && !held && !n.problem;
    _title.text = item[@"title"] ?: [item[@"name"] stringByDeletingPathExtension];
    int of = [item[@"of"] intValue];
    NSString *from = [@"From " stringByAppendingString:n.from ?: @"another device"];
    if (busy && of > 1) from = [from stringByAppendingFormat:@", %@ of %d", item[@"part"], of];
    _from.text = busy ? from : held ? n.held : n.problem ?: app ? @"Saved in Transplant’s folder. Install it with a tool such as SideStore." : [item[@"kind"] isEqual:@"engine"] ? engineHolds() ?: @"Transplant starts again with it." : @"It is in your library.";
    _title.numberOfLines = busy || held ? 1 : 2;
    [self picture:item mark:busy || held ? nil : done ? @"checkmark.circle.fill" : @"exclamationmark.triangle.fill"];
    double part = n.total ? MIN(1, (double)n.done / (double)n.total) : 0;
    _percent.hidden = !counts;
    _percent.text = [NSString stringWithFormat:@"%d%%", (int)(part * 100)];
    _bar.hidden = _foot.hidden = !busy && !held;
    [_bar setProgress:counts ? (float)part : 1 animated:_bar.progress < part && !UIAccessibilityIsReduceMotionEnabled()];
    _bar.alpha = held ? .55 : counts ? 1 : .35;
    if (busy && !coming) [_spin startAnimating]; else [_spin stopAnimating];
    _spin.hidden = !busy || coming;
    _size.text = coming || held ? [NSString stringWithFormat:@"%@ of %@", sizeText(n.done), sizeText(n.total)] : n.step;
    _left.text = coming ? leftText(n.left) : nil;
    _install.hidden = !done || !app || !sentApp();
    _close.hidden = busy && !coming;
    _hold.hidden = !coming && !(held && n.paused);
    UIButtonConfiguration *h = _hold.configuration;
    h.image = [UIImage systemImageNamed:n.paused ? @"play.circle.fill" : @"pause.circle.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightRegular]];
    if (_hold.accessibilityLabel == nil || [_hold.accessibilityLabel isEqual:@"Resume"] != n.paused) _hold.configuration = h;
    _hold.accessibilityLabel = n.paused ? @"Resume" : @"Pause";
    _close.accessibilityLabel = busy || held ? @"Stop receiving" : @"Close";
    _bar.accessibilityLabel = _title.text;
    _percent.accessibilityTraits = UIAccessibilityTraitUpdatesFrequently;
}
@end

// ---------------------------------------------------------------- saves that are the same everywhere

/* "2 minutes ago" says less about which of two saves is the wanted one than the time does. */
static NSString *whenText(double at) {
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateStyle = NSDateFormatterMediumStyle;
    f.timeStyle = NSDateFormatterShortStyle;
    f.doesRelativeDateFormatting = YES;
    return [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:at]];
}
static NSString *syncText(DaisyGame *g) {
    DaisySyncStatus *s = [DaisySync.shared statusOf:g.ident];
    switch (s.is) {
        case SyncSame: return [@"Same as " stringByAppendingString:s.name];
        case SyncSending: return [@"Going to " stringByAppendingString:s.name];
        case SyncWaiting: return [@"Newer on " stringByAppendingString:s.name];
        case SyncComing: return [@"Coming from " stringByAppendingString:s.name];
        case SyncSplit: return @"Choose";
        case SyncFailed: return [@"Not sent to " stringByAppendingString:s.name];
        case SyncAlone: break;
    }
    if (!nearby().macs.count) return @"No other device";
    if ([prefs() stringArrayForKey:syncOffKey].count >= nearby().macs.count) return @"Off";
    return !s.last ? @"When a device is near" : [s.mine[@"at"] doubleValue] > s.last.timeIntervalSince1970 ? @"Waiting for a device" : whenText(s.last.timeIntervalSince1970);
}
static NSString *syncNote(DaisyGame *g) {
    DaisySyncStatus *s = [DaisySync.shared statusOf:g.ident];
    if (s.is == SyncSplit) return [NSString stringWithFormat:@"This game was played here and on %@ since both had the same saves. Nothing changes until you choose. The saves you do not choose are kept as a backup.", s.name];
    if (s.is == SyncFailed) return s.problem;
    if (s.is == SyncWaiting) return [NSString stringWithFormat:@"%@ has newer saves. They come when the game is closed there.", s.name];
    if (!nearby().macs.count) return @"Pair your iPhone, iPad or Mac, and the saves of a game are the same on all of them.";
    return s.last && s.is == SyncAlone ? [NSString stringWithFormat:@"Last the same as %@. Saves go over when Transplant’s library is open on both and they are near each other.", s.name] :
        @"Saves and launch options go over by themselves when Transplant’s library is open on both devices and they are near each other. The older saves are backed up first.";
}
static NSString *copyText(NSDictionary *head) {
    int n = [head[@"files"] intValue];
    return n ? [NSString stringWithFormat:@"%@, %d %@, %@", whenText([head[@"at"] doubleValue]), n, n == 1 ? @"file" : @"files", sizeText([head[@"bytes"] unsignedLongLongValue])] : @"No saves";
}
/* The one question that syncing asks. then: play, for the way that goes on with this device's saves for now, or nil. */
static void chooseSaves(UIViewController *over, DaisyGame *g, dispatch_block_t play) {
    DaisySyncStatus *s = [DaisySync.shared statusOf:g.ident];
    if (s.is != SyncSplit) return;
    NSString *ident = g.ident, *peer = s.peer, *mine = [NSString stringWithFormat:@"This %@", device()];
    NSMutableArray *answers = [NSMutableArray arrayWithArray:@[
        [DaisyAnswer named:[@"Use the Saves of " stringByAppendingString:mine] kind:AnswerPlain does:^{ [DaisySync.shared keepMine:ident]; }],
        [DaisyAnswer named:[@"Use the Saves of " stringByAppendingString:s.name] kind:AnswerPlain does:^{ [DaisySync.shared take:ident from:peer]; }]]];
    if (play) [answers addObject:[DaisyAnswer named:@"Play and Choose Later" kind:AnswerPlain does:play]];
    [answers addObject:[DaisyAnswer named:@"Not Now" kind:AnswerCancel does:nil]];
    daisy_ask(over, [NSString stringWithFormat:@"Which saves of %@?", g.name], [NSString stringWithFormat:@"It was played on both since they had the same saves.\n\n%@\n%@\n\n%@\n%@\n\nBoth devices then have the ones you choose. The others are kept as a backup.",
        mine, copyText(s.mine), s.name, copyText(s.theirs)], answers);
}

/* Sending a game from here, as a Mac does. */
static void sendGame(UIViewController *over, DaisyGame *g, NSDictionary *to) {
    __weak UIViewController *weak = over;
    __block NSArray<DaisyParcel *> *all = nil;
    __block NSString *lacks = nil;
    during(over, @"Looking at the game", ^NSError *{ NSString *l = nil; all = daisy_game_parcels(g, &l); lacks = l; return nil; }, ^(BOOL ok) {
        if (!ok || !weak) return;
        NSString *much = sizeText([[all valueForKeyPath:@"@sum.room"] unsignedLongLongValue]);
        daisy_ask(weak, [NSString stringWithFormat:@"Send %@ to %@?", g.name, to[@"name"]], [NSString stringWithFormat:@"%@It takes about %@ there. Keep Transplant’s library open on both.\n\nSend games only to your own devices: a copy can hold the account it was made with.",
            lacks ? [lacks stringByAppendingString:@"\n\n"] : @"", much], @[
            [DaisyAnswer named:@"Send" kind:AnswerPlain does:^{
                for (DaisyParcel *p in all) if ([p.kind isEqual:@"files"] && [g.ident isEqual:daisy_running()] && !daisy_running_ended()) { if (weak) daisy_tell(weak, @"The game is open", @"Close it first."); return; }
                [nearby() send:all title:g.name to:to[@"id"]];
            }], [DaisyAnswer named:@"Cancel" kind:AnswerCancel does:nil]]);
    });
}
static NSString *deviceMark(NSString *model) { return [model hasPrefix:@"Mac"] ? @"macbook" : [model hasPrefix:@"iPhone"] ? @"iphone" : @"ipad"; }
static BOOL isNear(NSDictionary *m) { return [nearby().nearby containsObject:m[@"id"]] || [DaisySync.shared.linked containsObject:m[@"id"]]; }

/* One paired device: what goes between it and this one. */
@interface DaisyDevicePage : DaisyRows
@property(nonatomic) NSDictionary *peer;
@end
@implementation DaisyDevicePage { BOOL _sending; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _peer[@"name"];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(news) name:DaisyNearbyChanged object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(look) name:DaisySyncChanged object:nil];
    [self look];
}
- (void)news {
    if (_sending && nearby().out && !nearby().out.over) return;
    [self look];
}
- (void)look {
    __weak typeof(self) weak = self;
    _sending = nearby().out && !nearby().out.over;
    NSString *ident = _peer[@"id"], *name = _peer[@"name"];
    BOOL mac = [_peer[@"model"] hasPrefix:@"Mac"], near = isNear(_peer);
    NSMutableArray *off = [NSMutableArray arrayWithArray:[prefs() stringArrayForKey:syncOffKey] ?: @[]];
    UISwitch *s = [UISwitch new];
    s.on = ![off containsObject:ident];
    s.accessibilityLabel = @"Sync Saves";
    [s addAction:[UIAction actionWithHandler:^(UIAction *a) {
        [off removeObject:ident];
        if (!((UISwitch *)a.sender).on) [off addObject:ident];
        [prefs() setObject:off forKey:syncOffKey];
        DaisySync.shared.off = [NSSet setWithArray:off];
    }] forControlEvents:UIControlEventValueChanged];
    DaisyRow *sync = [DaisyRow named:@"Sync Saves" detail:nil symbol:@"arrow.triangle.2.circlepath" does:^{ [s setOn:!s.on animated:YES]; [s sendActionsForControlEvents:UIControlEventValueChanged]; }];
    sync.control = s;
    NSMutableArray *groups = [NSMutableArray arrayWithArray:@[
        @[@"", @[[DaisyRow named:near ? @"Nearby" : @"Not nearby" detail:mac ? @"Mac" : _peer[@"model"] symbol:deviceMark(_peer[@"model"]) does:nil]], near ? @"" : [NSString stringWithFormat:@"Open Transplant’s library on %@, with Wi‑Fi on. The two do not need a network.", name]],
        @[@"", @[sync], @"Saves and launch options of the games that both have. Saves of a game go over once it is closed. Frame rate, resolution and controls stay each device’s own, except what a game keeps among its saves."]]];
    if (!mac) {
        NSMutableArray *games = [NSMutableArray array];
        BOOL busy = _sending, there = [nearby().nearby containsObject:ident];
        for (DaisyGame *g in shelfGames()) if (!g.sample && !g.problem) {
            DaisyRow *row = [DaisyRow named:g.name detail:nil symbol:@"gamecontroller" does:busy || !there ? nil : ^{ if (weak) sendGame(weak, g, weak.peer); }];
            row.more = !busy && there;
            [games addObject:row];
        }
        if (games.count) [groups addObject:@[@"Send a game", games, busy ? @"One game goes at a time." : there ? @"" : @"This works while the two are near each other."]];
    }
    DaisyRow *forget = [DaisyRow named:mac ? @"Forget This Mac" : @"Forget This Device" detail:nil symbol:@"minus.circle" does:^{
        if (weak) daisy_ask(weak, [NSString stringWithFormat:@"Forget %@?", name], @"The two stop syncing, and neither can send games to the other until you pair them again. Games and saves stay on both.", @[
            [DaisyAnswer named:@"Keep" kind:AnswerCancel does:nil], [DaisyAnswer named:@"Forget" kind:AnswerRemoves does:^{ [nearby() forget:ident]; [weak.navigationController popViewControllerAnimated:YES]; }]]);
    }];
    forget.removes = YES;
    [groups addObject:@[@"", @[forget]]];
    self.groups = groups;
}
@end

static void openSettings(void) { [UIApplication.sharedApplication openURL:[NSURL URLWithString:UIApplicationOpenSettingsURLString] options:@{} completionHandler:nil]; }
/* New devices see this one only while this is open. */
@interface DaisyFromMac : DaisyRows
@property(nonatomic) BOOL once;                             /* closes by itself when a device was paired */
@end
@implementation DaisyFromMac { BOOL _was; NSUInteger _before; UIViewController *_question; DaisyArrival *_arrival, *_sending; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Your Devices";
    [self done:@selector(finish)];
    DaisyNearby *n = nearby();
    _before = n.macs.count;
    __weak typeof(self) weak = self;
    n.ask = ^(NSString *other, NSString *number, void (^answer)(BOOL)) {
        typeof(self) me = weak;
        if (!me.view.window || me.presentedViewController) { answer(NO); return; }
        NSString *spaced = [NSString stringWithFormat:@"%@ %@", [number substringToIndex:3], [number substringFromIndex:3]];
        fprintf(stderr, "Transplant nearby: asking about another device\n");
        daisy_ask(me, spaced, [NSString stringWithFormat:@"Is this the number on %@?\n\nPaired devices can send games here and keep saves the same, whenever the library is open.", other], @[
            [DaisyAnswer named:@"It Matches" kind:AnswerPlain does:^{ answer(YES); }], [DaisyAnswer named:@"Cancel" kind:AnswerCancel does:^{ answer(NO); }]]);
        me->_question = me.presentedViewController;
    };
    n.withdrawn = ^{
        typeof(self) me = weak;
        if (me && me->_question && me.presentedViewController == me->_question) [me dismissViewControllerAnimated:YES completion:^{ daisy_tell(weak, @"Pairing stopped", @"The other device canceled it, or nobody answered. You can start again."); }];
    };
    for (NSNotificationName x in @[DaisyNearbyChanged, DaisySyncChanged]) [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(news) name:x object:nil];
    [self look];
}
/* iOS asks about the local network as soon as this begins, once, and a No is hard to take back. So the person hears why first. */
- (BOOL)told { return nearby().macs.count || [prefs() boolForKey:networkKey]; }
- (void)viewDidAppear:(BOOL)animated { [super viewDidAppear:animated]; if (self.told && !nearby().pairing) nearby().pairing = YES; }
- (void)viewDidDisappear:(BOOL)animated { [super viewDidDisappear:animated]; if (!self.view.window && !self.presentedViewController) nearby().pairing = NO; }
- (void)dealloc { DaisyNearby *n = DaisyNearby.shared; n.ask = nil; n.withdrawn = nil; if (n.pairing) n.pairing = NO; }
- (void)finish { if (self.navigationController.viewControllers.firstObject == self) [self dismissViewControllerAnimated:YES completion:nil]; else [self.navigationController popViewControllerAnimated:YES]; }
- (void)goBack { [self finish]; }
- (void)news {                                              // a file on its way changes one row, many times a second
    DaisyNearby *n = nearby();
    if (_once && n.macs.count > _before) {                  // the row shows it for a moment, then it is back where it was asked for
        _once = NO;
        __weak typeof(self) weak = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (weak.view.window && !weak.presentedViewController) [weak finish]; });
    }
    BOOL moves = n.what || (n.out && !n.out.over);
    if (moves && _was && (!n.item || _arrival) && (!n.out || _sending)) { [_arrival show]; [_sending show]; } else [self look];
}
- (void)look {
    __weak typeof(self) weak = self;
    DaisyNearby *n = nearby();
    NSMutableArray *groups = [NSMutableArray array], *paired = [NSMutableArray array], *found = [NSMutableArray array];
    _was = n.what || (n.out && !n.out.over);
    _arrival = _sending = nil;
    if (!self.told) {
        DaisyRow *go = [DaisyRow named:@"Continue" detail:nil symbol:@"wifi" does:^{ [prefs() setBool:YES forKey:networkKey]; nearby().pairing = YES; [weak look]; }];
        go.strong = YES;
        self.groups = @[@[@"Before you pair", @[go], [NSString stringWithFormat:@"iOS asks next whether Transplant may find devices on your local network. Choose Allow, or your Mac and this %@ cannot see each other.\n\nTransplant looks only for devices of yours that have Transplant open. Games and saves go straight from one to the other, not over the internet.", device()]]];
        return;
    }
    if (n.item) {
        DaisyRow *row = [DaisyRow new];
        row.view = _arrival = [[DaisyArrival alloc] initWithCard:NO over:self];
        if (n.what && [n.step isEqual:@"Receiving"]) row.does = ^{ typeof(self) me = weak; if (me) [me->_arrival close]; };
        else if (n.held && n.paused) row.does = ^{ [nearby() resume]; };
        else if (n.held) row.does = ^{ typeof(self) me = weak; if (me) [me->_arrival close]; };
        else if (!n.what && !n.problem && [n.item[@"kind"] isEqual:@"app"]) row.does = ^{ typeof(self) me = weak; if (me) install(me, me->_arrival, sentApp()); };
        [groups addObject:@[@"", @[row], n.what ? @"Keep Transplant open until it is done." : n.held ? @"What is here is kept. It goes on when both devices are near each other with Transplant open." : @""]];
    } else if (n.problem) {
        DaisyRow *open = [DaisyRow named:@"Open Settings" detail:nil symbol:@"gear" does:^{ openSettings(); }];
        open.strong = YES;
        NSArray *why = @[[DaisyRow named:n.problem detail:nil symbol:@"exclamationmark.triangle.fill" does:nil]];
        [groups addObject:@[@"", n.unseen ? [why arrayByAddingObject:open] : why]];
    }
    if (n.out) {
        DaisyRow *row = [DaisyRow new];
        row.view = _sending = [[DaisyArrival alloc] initWithCard:NO over:self];
        _sending.sends = YES;
        [_sending show];
        row.does = ^{ typeof(self) me = weak; if (me) [me->_sending close]; };
        [groups addObject:@[@"", @[row], n.out.over ? @"" : @"Keep Transplant’s library open on both until it is done."]];
    }
    NSArray *off = [prefs() stringArrayForKey:syncOffKey];
    BOOL macs = NO;
    for (NSDictionary *m in n.macs) {
        macs |= [m[@"model"] hasPrefix:@"Mac"];
        BOOL synced = [DaisySync.shared.linked containsObject:m[@"id"]];
        DaisyRow *r = [DaisyRow named:m[@"name"] detail:synced ? @"Connected" : [off containsObject:m[@"id"]] ? @"Sync off" : isNear(m) ? @"Nearby" : @"Not nearby" symbol:deviceMark(m[@"model"]) does:^{
            DaisyDevicePage *p = [DaisyDevicePage new];
            p.peer = m;
            [weak.navigationController pushViewController:p animated:YES];
        }];
        r.more = YES;
        [paired addObject:r];
    }
    if (paired.count) [groups addObject:@[@"Paired", paired, @"Saves stay the same on all of these. Choose a device to send it a game or to forget it."]];
    for (NSDictionary *m in n.strangers) {
        BOOL known = NO;
        for (NSDictionary *k in n.macs) known |= [k[@"id"] isEqual:m[@"id"]];
        if (known) continue;
        DaisyRow *r = [DaisyRow named:m[@"name"] detail:n.meeting ? nil : @"Pair" symbol:@"plus.circle.fill" does:n.meeting ? nil : ^{ [nearby() pairWith:m[@"id"]]; }];
        r.strong = !n.meeting;
        [found addObject:r];
    }
    [found addObject:[DaisyRow named:[NSString stringWithFormat:@"This %@: %@", device(), n.name] detail:n.meeting ? @"Pairing…" : @"Visible now" symbol:deviceMark(device()) does:nil]];
    [groups addObject:@[@"Pair a device", found, @"With a Mac: open the Transplant app there, press + next to Devices, then Pair next to this name.\nWith an iPhone or iPad: open this same page there, and it appears here.\n\nBoth then show the same number, so you know it is the right one. Keep them near each other with Wi‑Fi on."]];
    if (macs) {
        UISwitch *s = [UISwitch new];
        s.on = n.logs;
        s.accessibilityLabel = @"Live Log";
        [s addAction:[UIAction actionWithHandler:^(UIAction *a) { BOOL on = ((UISwitch *)a.sender).on; [prefs() setBool:on forKey:liveLogKey]; nearby().logs = on; }] forControlEvents:UIControlEventValueChanged];
        DaisyRow *live = [DaisyRow named:@"Live Log" detail:nil symbol:@"text.alignleft" does:^{ [s setOn:!s.on animated:YES]; [s sendActionsForControlEvents:UIControlEventValueChanged]; }];
        live.control = s;
        [groups addObject:@[@"For finding problems", @[live], n.watched ? @"A Mac is reading the log now." : @"A paired Mac can read what Transplant and your games write, also while you play. It names files on this device. Turn it off when you are done."]];
    }
    self.groups = groups;
}
@end

/* The devices a game can go to. */
@interface DaisySendTo : DaisyRows
@property(nonatomic) DaisyGame *game;
@end
@implementation DaisySendTo { DaisyArrival *_sending; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = [@"Send " stringByAppendingString:_game.name];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(look) name:DaisyNearbyChanged object:nil];
    [self look];
}
- (void)look {
    __weak typeof(self) weak = self;
    DaisyNearby *n = nearby();
    BOOL busy = n.out && !n.out.over;
    if (busy && _sending) { [_sending show]; return; }
    _sending = nil;
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *m in n.macs) if (![m[@"model"] hasPrefix:@"Mac"]) {
        BOOL near = [n.nearby containsObject:m[@"id"]];
        DaisyRow *row = [DaisyRow named:m[@"name"] detail:busy ? nil : near ? @"Nearby" : @"Not nearby" symbol:deviceMark(m[@"model"]) does:busy || !near ? nil : ^{ if (weak) sendGame(weak, weak.game, m); }];
        row.more = !busy && near;
        [rows addObject:row];
    }
    NSMutableArray *groups = [NSMutableArray array];
    if (n.out) {
        DaisyRow *row = [DaisyRow new];
        DaisyArrival *a = [[DaisyArrival alloc] initWithCard:NO over:self];
        if (busy) _sending = a;
        a.sends = YES;
        [a show];
        row.view = a;
        [groups addObject:@[@"", @[row], busy ? @"You can go back to the library. Keep Transplant open on both." : @""]];
    }
    [groups addObject:rows.count ? @[@"Your devices", rows, @"Open Transplant’s library there. What is there already is not sent again, and a transfer that is cut off goes on where it was."] :
        @[@"", @[[DaisyRow named:@"No other iPhone or iPad is paired" detail:nil symbol:@"ipad.and.iphone" does:nil]], @"Pair one under Your Devices in the settings of the library."]];
    self.groups = groups;
}
@end

// ---------------------------------------------------------------- adding a game

@interface DaisyAddGame : DaisyRows
@property(nonatomic, copy) void (^added)(NSString *ident);  /* nil: something else changed */
@end
@implementation DaisyAddGame { NSString *_got; }
- (void)arrived { if (!nearby().what && ![nearby().last isEqual:_got]) { _got = nearby().last; [self look]; } }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Add a Game";
    [self done:@selector(finish)];
    _got = nearby().last;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(arrived) name:DaisyNearbyChanged object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(look) name:UIApplicationDidBecomeActiveNotification object:nil];
    [self look];
}
- (void)finish { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)look {
    __weak typeof(self) weak = self;
    NSMutableArray *groups = [NSMutableArray array], *here = [NSMutableArray array];
    NSMutableSet *used = [NSMutableSet set];                // zips that a game is played from
    for (DaisyGame *g in daisy_games(NO)) { DaisyGameSource *z = [[DaisyGameSource alloc] initWithRoot:g.root]; if (z.name && !z.place) [used addObject:z.name]; }
    for (NSURL *u in inDocuments(@[packageEnding, engineEnding, @"p12", @"pfx", @"zip", @"ipa"])) {
        if ([u.pathExtension.lowercaseString isEqual:@"ipa"]) {
            [here addObject:[DaisyRow named:u.lastPathComponent.stringByDeletingPathExtension detail:@"An app. Open it with the tool you install apps with, such as SideStore." symbol:@"square.and.arrow.up"
                does:^{ typeof(self) me = weak; if (me) install(me, me.from, u); }]];
            continue;
        }
        if ([u.pathExtension.lowercaseString isEqual:engineEnding]) {
            [here addObject:[DaisyRow named:u.lastPathComponent.stringByDeletingPathExtension detail:@"An update for Transplant" symbol:@"arrow.down.circle.fill" does:^{ [weak take:u]; }]];
            continue;
        }
        if ([used containsObject:u.lastPathComponent]) continue;
        BOOL zip = [u.pathExtension.lowercaseString isEqual:@"zip"], game = [u.pathExtension.lowercaseString isEqual:packageEnding];
        NSNumber *size = nil;
        [u getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
        DaisyRow *r = [DaisyRow named:u.lastPathComponent.stringByDeletingPathExtension
            detail:zip ? [NSString stringWithFormat:@"Game files, %@. Open the game they belong to and Transplant uses them.", sizeText(size.unsignedLongLongValue)] : game ? [@"Game file, " stringByAppendingString:sizeText(size.unsignedLongLongValue)] : @"Signing certificate"
            symbol:zip ? @"doc.zipper" : game ? @"plus.circle.fill" : @"key.fill" does:zip ? ^{
                daisy_ask(weak, [NSString stringWithFormat:@"Delete %@?", u.lastPathComponent], [NSString stringWithFormat:@"No game here is played from it, and deleting it frees %@. This cannot be undone.", sizeText(size.unsignedLongLongValue)], @[
                    [DaisyAnswer named:@"Keep File" kind:AnswerCancel does:nil], [DaisyAnswer named:@"Delete File" kind:AnswerRemoves does:^{ [fm() removeItemAtURL:u error:nil]; [weak look]; }]]);
            } : ^{ [weak take:u]; }];
        r.strong = !zip;
        [here addObject:r];
    }
    if (here.count) [groups addObject:@[@"Found on this device", here]];
    DaisyRow *file = [DaisyRow named:@"Choose a Game File" detail:nil symbol:@"folder" does:^{ [weak pick]; }];
    file.more = YES;
    DaisyRow *mac = [DaisyRow named:@"Get from Another Device" detail:nil symbol:@"macbook.and.iphone" does:^{ [weak.navigationController pushViewController:[DaisyFromMac new] animated:YES]; }];
    mac.more = YES;
    [groups addObject:@[here.count ? @"Somewhere else" : @"", @[mac, file],
        @"The Transplant app on your Mac makes a game file from a game you own, and can send it here over Wi‑Fi. You can also put the file, which ends in .transplant, into Transplant’s folder in the Files app. It then shows up here."]];
    if (unsignedApp()) {
        DaisyRow *key = [DaisyRow named:@"Add Signing Certificate" detail:nil symbol:@"key.fill" does:^{ if (weak) askCertificate(weak, weak.from, ^{ [weak look]; if (weak.added) weak.added(nil); }); }];
        key.more = YES;
        [groups addObject:@[@"Needed once", @[key], @"Apple lets a game run only when it is signed. Your certificate is that signature, and it stays on this device."]];
    }
    self.groups = groups;
}
- (void)take:(NSURL *)file {
    __weak typeof(self) weak = self;
    if ([file.pathExtension caseInsensitiveCompare:engineEnding] == NSOrderedSame) {
        during(self, @"Signing the update", ^NSError *{ return reading(file, ^NSError *(NSURL *u) { NSError *e = nil; return daisy_engine_take(u, nil, &e) ? nil : e; }); }, ^(BOOL ok) {
            typeof(self) me = weak;
            if (ok && me) offerToDelete(me, file, @"The update is ready", @"Transplant starts again with it once this page is closed and no game is open.", ^{ [weak finish]; renewEngine(); });
        });
        return;
    }
    if ([file.pathExtension caseInsensitiveCompare:packageEnding] != NSOrderedSame) { addCertificate(self, file, ^{ [weak look]; if (weak.added) weak.added(nil); }); return; }
    __block NSString *ident = nil;
    during(self, @"Adding the game", ^NSError *{
        return reading(file, ^NSError *(NSURL *u) { NSError *e = nil; NSString *who = nil; BOOL ok = daisy_game_add(u, &who, &e); ident = who; return ok ? nil : e; });
    }, ^(BOOL ok) {
        typeof(self) me = weak;
        if (!ok || !me) return;
        if (me.added) me.added(ident);
        [me look];
        offerToDelete(me, file, @"Added to your library", unsignedApp() ? @"Add your signing certificate next. Apple lets a game run only when it is signed." : @"It is ready to play.", ^{ if (!unsignedApp()) [weak finish]; });
    });
}
- (void)pick { __weak typeof(self) weak = self; pickFile(self, @[[UTType typeWithFilenameExtension:packageEnding] ?: UTTypeData, [UTType typeWithFilenameExtension:engineEnding] ?: UTTypeData], ^(NSURL *u) { [weak take:u]; }); }
@end

// ---------------------------------------------------------------- Transplant's settings

@interface DaisyAppSettings : DaisyRows
@property(nonatomic, copy) dispatch_block_t changed;
@end
@implementation DaisyAppSettings { NSMutableDictionary<NSString *, NSString *> *_sizes; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Settings";
    [self done:@selector(finish)];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(look) name:@"DaisyPadsChanged" object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(look) name:DaisyControlsChanged object:nil];
    [self look];
    NSArray<DaisyGame *> *all = daisy_games(NO);
    __weak typeof(self) weak = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSMutableDictionary *sizes = [NSMutableDictionary dictionary];
        for (DaisyGame *g in all) sizes[g.name] = usesText(g);
        dispatch_async(dispatch_get_main_queue(), ^{ typeof(self) me = weak; if (me) { me->_sizes = sizes; [me look]; } });
    });
}
- (void)finish { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)look {
    __weak typeof(self) weak = self;
    NSMutableArray *groups = [NSMutableArray array];
    NSString *pad = daisy_pad_name();
    DaisyRow *guide = [DaisyRow named:@"Buttons" detail:nil symbol:@"questionmark.circle" does:^{
        daisy_tell(weak, @"Controller buttons", @"In the library, left and right choose a game, A plays it, Y opens its page and Menu opens settings. B goes back.\n\nIn a game, hold View and Menu together to open its settings. Back to Library is there.");
    }];
    guide.more = YES;
    [groups addObject:@[@"Controller", @[[DaisyRow named:pad ?: @"No controller connected" detail:pad ? @"Connected" : nil symbol:@"gamecontroller.fill" does:nil], guide],
        pad ? @"" : @"Connect one in the Bluetooth settings of this device. Touch controls stay available in every game."]];
    NSUInteger own = daisy_controls().made.count;
    DaisyRow *touch = [DaisyRow named:@"Controls" detail:own ? [NSString stringWithFormat:@"Global and %lu %@", (unsigned long)own, own == 1 ? @"profile" : @"profiles"] : @"Global" symbol:@"hand.tap" does:^{
        [weak.navigationController pushViewController:daisy_controls_list() animated:YES]; }];
    touch.more = YES;
    [groups addObject:@[@"On the screen", @[touch], @"The gamepad, trackpad and keys that games have on the screen, for all of them or for some."]];
    if (daisy_sign_team()) {
        NSString *who = daisy_sign_name();
        NSDate *until = daisy_sign_until();
        NSDateFormatter *f = [NSDateFormatter new];
        f.dateStyle = NSDateFormatterMediumStyle;
        DaisyRow *key = [DaisyRow named:@"Signing Certificate" detail:!who ? @"Not added" : !until ? @"Added" : expired() ? @"Expired" : [@"Until " stringByAppendingString:[f stringFromDate:until]]
                                 symbol:who && !expired() ? @"checkmark.seal.fill" : @"exclamationmark.triangle.fill" does:^{ if (weak) askCertificate(weak, weak.from, ^{ [weak look]; if (weak.changed) weak.changed(); }); }];
        key.more = YES;
        [groups addObject:@[@"Signing", @[key], expired() ? @"Certificates last for a limited time. Get the new one from the tool that installed Transplant, and add it here." : who ? @"Transplant signs each new game with it. It stays on this device." :
            @"Apple lets a game run only when it is signed. Your certificate is that signature, and it stays on this device."]];
    }
    NSMutableArray *room = [NSMutableArray array];
    for (NSString *name in [_sizes.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) [room addObject:[DaisyRow named:name detail:_sizes[name] symbol:nil does:nil]];
    if (room.count) [groups addObject:@[@"Storage", room, @"What each game takes on this device, with its files and saves."]];
    DaisyRow *cloud = [DaisyRow named:@"Sync Saves with iCloud" detail:nil symbol:@"icloud" does:nil];
    [self later:cloud why:@"Your saves will follow you through iCloud. Until then, paired devices keep them the same when both have Transplant open near each other."];
    UISwitch *samples = [UISwitch new];
    samples.on = [prefs() boolForKey:samplesKey];
    [samples addTarget:self action:@selector(samples:) forControlEvents:UIControlEventValueChanged];
    DaisyRow *show = [DaisyRow named:@"Show Sample Games" detail:nil symbol:@"sparkles.rectangle.stack" does:nil];
    show.control = samples;
    DaisyRow *macs = [DaisyRow named:@"Your Devices" detail:nil symbol:@"macbook.and.iphone" does:^{ [weak.navigationController pushViewController:[DaisyFromMac new] animated:YES]; }];
    macs.more = YES;
    macs.detail = nearby().macs.count ? [NSString stringWithFormat:@"%lu", (unsigned long)nearby().macs.count] : @"None";
    [groups addObject:@[@"Library", @[macs, cloud, show], @"Sample games show what the library looks like in every state. They do not run."]];
    DaisyRow *logs = [DaisyRow named:@"Share Logs" detail:nil symbol:@"square.and.arrow.up" does:^{ typeof(self) me = weak; if (me) daisy_logs_share(me.from ?: me.view, me); }];
    DaisyRow *how = [DaisyRow named:@"How Transplant Works" detail:nil symbol:@"sparkles" does:^{ if (weak) openGuide(weak, NO); }];
    DaisyRow *first = [DaisyRow named:@"Playing a Game" detail:nil symbol:@"play.circle" does:^{ if (weak) showFirstGame(weak, nil, nil); }];
    how.more = first.more = YES;
    [groups addObject:@[@"Help", @[how, first, logs], @"Logs say what Transplant did. Share them with whoever helps you when something goes wrong."]];
    NSString *version = [NSString stringWithFormat:@"%@ (%@)", [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"], daisy_engine_number()];
    BOOL newer = ![daisy_engine_number() isEqual:daisy_engine_app_number()];
    [groups addObject:@[@"About", @[[DaisyRow named:@"Version" detail:version symbol:@"info.circle" does:nil]],
        newer ? [NSString stringWithFormat:@"It came as an update of the installed app, which is version %@.", daisy_engine_app_number()] : @""]];
    self.groups = groups;
}
- (void)samples:(UISwitch *)s { [prefs() setBool:s.on forKey:samplesKey]; if (_changed) _changed(); }
@end

// ---------------------------------------------------------------- what a game starts with

@interface DaisyOptionsPage : DaisyRows <UITextFieldDelegate>
@property(nonatomic) DaisyGame *game;
@end
@implementation DaisyOptionsPage { UITextField *_line; }
- (NSString *)built { return [_game.settings stringForKey:daisyBuiltKey]; }
- (NSString *)builtLine { return daisy_options_line(daisy_split_built(self.built)); }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Launch Options";
    _line = daisy_options_field();
    _line.text = [_game.settings stringForKey:daisyOptionsKey] ?: self.builtLine;
    if (!self.built) _line.placeholder = @"The game’s own";
    _line.delegate = self;
    [_line addTarget:self action:@selector(typed) forControlEvents:UIControlEventEditingChanged];
    [self look];
}
- (void)look {
    UIView *box = [UIView new];
    _line.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:_line];
    [NSLayoutConstraint activateConstraints:@[[_line.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:20], [_line.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-16],
        [_line.topAnchor constraintEqualToAnchor:box.topAnchor], [_line.bottomAnchor constraintEqualToAnchor:box.bottomAnchor], [_line.heightAnchor constraintGreaterThanOrEqualToConstant:52]]];
    DaisyRow *field = [DaisyRow new];
    field.view = box;
    __weak typeof(self) weak = self;
    BOOL own = [_game.settings stringForKey:daisyOptionsKey] != nil;
    DaisyRow *reset = [DaisyRow named:@"Reset" detail:own ? nil : @"Not changed" symbol:@"arrow.uturn.backward" does:own ? ^{ [weak reset]; } : nil];
    NSString *line = self.builtLine;
    NSDictionary *info = _game.folder ? [NSDictionary dictionaryWithContentsOfURL:[_game.folder URLByAppendingPathComponent:@"Info.plist"] error:nil] : nil;
    self.groups = @[@[@"", @[field, reset], [[@"Used the next time you press Play, and on your other devices. Put quotes around an option with spaces. " stringByAppendingString:!self.built ?
        @"Transplant shows the game’s own options here once it has opened the game. What you write is used in place of them." : line.length ? [@"Reset goes back to the game’s own: " stringByAppendingString:line] : @"The game has none of its own."] stringByAppendingString:daisy_starter_note(info)]]];
}
- (void)typed { daisy_keep_options_in(_game.settings, self.built ? daisy_split_built(self.built) : nil, _line.text); }
- (void)reset { [_line resignFirstResponder]; daisy_keep_options_in(_game.settings, nil, nil); _line.text = self.builtLine; [self look]; }
- (void)textFieldDidEndEditing:(UITextField *)f { (void)f; [self look]; }
- (BOOL)textFieldShouldReturn:(UITextField *)f { [f resignFirstResponder]; return NO; }
- (BOOL)textField:(UITextField *)f shouldChangeCharactersInRange:(NSRange)range replacementString:(NSString *)t { return !t.length || f.text.length - range.length + t.length <= daisyOptionsLongest; }
- (void)padPress:(DaisyPress)press {
    if (press == PressA && _line.isFirstResponder) [_line resignFirstResponder];       // also what Return on a keyboard comes as
    else if (press == PressA && self.at.row == 0 && self.at) [_line becomeFirstResponder];
    else [super padPress:press];
}
@end

/* Where a game's files are, and the ways to get them here: the zip it is played from, or all of them unpacked. */
@interface DaisyFilesPage : DaisyRows <UIDocumentPickerDelegate>
@property(nonatomic) DaisyGame *game;
@end
@implementation DaisyFilesPage { UISwitch *_stream; BOOL _streaming, _moving; NSTimer *_poll; NSArray<NSURL *> *_zips; unsigned long long _movable; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Game Files";
    _stream = [UISwitch new];
    [_stream addTarget:self action:@selector(turned) forControlEvents:UIControlEventValueChanged];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(again) name:UIApplicationDidBecomeActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(again) name:DaisyNearbyChanged object:nil];
    [self look];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    __weak typeof(self) weak = self;
    _poll = [NSTimer scheduledTimerWithTimeInterval:1.5 repeats:YES block:^(NSTimer *t) { (void)t; if (weak.game.state == GameDriveAway) [weak again]; }];     // until the drive is back
    [self again];
}
- (void)viewWillDisappear:(BOOL)animated { [super viewWillDisappear:animated]; [_poll invalidate]; _poll = nil; }
- (void)again {
    DaisyGame *g = _game;
    if (self.presentedViewController || nearby().what) return;
    __weak typeof(self) weak = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        g.zip = g.place = nil;
        g.moved = NO;
        daisy_game_settle(g);
        DaisyGameState state = daisy_game_state(g);
        NSArray *zips = daisy_zips_of(0);
        unsigned long long movable = state == GameReady ? daisy_game_movable(g) : 0;
        dispatch_async(dispatch_get_main_queue(), ^{ typeof(self) me = weak; if (me && (g.state != state || movable != me->_movable || ![zips isEqual:me->_zips])) { g.state = state; me->_zips = zips; me->_movable = movable; [me look]; } });
    });
}
- (BOOL)wants { return [_game.settings objectForKey:@"DaisyPlayFromZip"] ? [_game.settings boolForKey:@"DaisyPlayFromZip"] : YES; }
- (void)look {
    __weak typeof(self) weak = self;
    DaisyGame *g = _game;
    BOOL here = g.state == GameReady, away = g.state == GameDriveAway, zipped = g.zip != nil;
    NSMutableArray *groups = [NSMutableArray array];
    _stream.on = here || away ? zipped : self.wants;
    DaisyRow *play = [DaisyRow named:@"Play from the Zip" detail:nil symbol:@"doc.zipper" does:nil];
    play.control = _stream;
    _stream.accessibilityLabel = play.title;
    _stream.enabled = !away;
    DaisyRow *zip = [DaisyRow named:here || away ? @"Choose Another Zip" : @"Choose a Zip" detail:nil symbol:@"folder" does:^{ [weak pick:UTTypeZIP]; }],
             *folder = [DaisyRow named:@"Choose a Folder" detail:nil symbol:@"folder.badge.plus" does:^{ [weak pick:UTTypeFolder]; }],
             *mac = [DaisyRow named:@"Get from Another Device" detail:nil symbol:@"macbook.and.iphone" does:^{ [weak.navigationController pushViewController:[DaisyFromMac new] animated:YES]; }];
    zip.more = folder.more = mac.more = YES;
    if (here || away) {
        NSString *where = zipped ? g.place ? [@"On " stringByAppendingString:g.place] : g.moved ? @"In another folder" : [@"On this " stringByAppendingString:device()] : nil;
        DaisyRow *now = [DaisyRow named:zipped ? g.zip : @"Installed" detail:away ? @"Not connected" : where ?: [@"On this " stringByAppendingString:device()] symbol:away ? @"externaldrive.badge.xmark" : zipped && g.place ? @"externaldrive.fill" : @"checkmark.circle.fill" does:nil];
        [groups addObject:@[@"In use", @[now, play], away ? g.place ? [NSString stringWithFormat:@"Connect %@. The game can be played as soon as it is there.", g.place] : @"The zip is no longer where it was. Put it back, or choose where it is now." :
            zipped ? @"The game reads its large files from the zip, so there is no second copy. Keep the zip where it is." : @"All files are unpacked, and the game needs no zip."]];
        DaisyRow *move = [DaisyRow named:@"Move to a Folder or Drive" detail:_movable ? sizeText(_movable) : nil symbol:@"externaldrive.badge.plus" does:^{ [weak askToMove]; }],
                 *back = [DaisyRow named:[NSString stringWithFormat:@"Move Back to This %@", device()] detail:_movable ? sizeText(_movable) : nil symbol:@"iphone.gen3" does:^{ [weak askToMoveBack]; }];
        move.more = YES;
        NSMutableArray *moves = [NSMutableArray array];
        if (here && _movable) [moves addObject:move];
        if (here && _movable && (g.moved || g.place)) [moves addObject:back];
        if (moves.count) [groups addObject:@[@"Move Game Files", moves, [NSString stringWithFormat:@"The large files are copied and checked before the old ones are removed. The game itself, its saves and your changes stay on this %@.", device()]]];
        [groups addObject:@[away ? @"Find or replace it" : @"Use another zip", @[zip, mac]]];
    } else {
        NSMutableArray *found = [NSMutableArray array];
        for (NSURL *u in _zips) {
            NSNumber *n = nil;
            [u getResourceValue:&n forKey:NSURLFileSizeKey error:nil];
            DaisyRow *r = [DaisyRow named:[@"Use " stringByAppendingString:u.lastPathComponent] detail:sizeText(n.unsignedLongLongValue) symbol:@"plus.circle.fill" does:^{ [weak take:u streaming:weak.wants]; }];
            r.strong = YES;
            [found addObject:r];
        }
        if (found.count) [groups addObject:@[@"Found on this device", found]];
        [groups addObject:@[found.count ? @"Somewhere else" : @"", @[mac, zip, folder], @"The game needs the files your Mac made for it, as a zip or as a folder."]];
        [groups addObject:@[@"", @[play], self.wants ? @"The zip stays where it is and the game reads from it. No second copy." : [NSString stringWithFormat:@"The game is unpacked to this %@. You can delete the zip afterwards.", device()]]];
    }
    self.groups = groups;
}
- (void)turned {
    BOOL on = _stream.on;
    DaisyGame *g = _game;
    if (g.state == GameNeedsFiles) { [g.settings setBool:on forKey:@"DaisyPlayFromZip"]; [self look]; return; }
    _stream.on = !on;                                       // it moves once the files have
    __weak typeof(self) weak = self;
    NSURL *found = on ? _zips.firstObject : [[[DaisyGameSource alloc] initWithRoot:g.root] open];
    if (!on && !found) { daisy_tell(self, @"The zip is not connected", @"Connect its drive first. The large game files are copied from it."); return; }
    NSMutableArray *answers = [NSMutableArray array];
    if (found) [answers addObject:[DaisyAnswer named:on ? [@"Use " stringByAppendingString:found.lastPathComponent] : @"Unpack" kind:AnswerPlain does:^{ [weak take:found streaming:on]; }]];
    if (on) [answers addObject:[DaisyAnswer named:@"Choose a Zip" kind:AnswerPlain does:^{ [weak pick:UTTypeZIP]; }]];
    [answers addObject:[DaisyAnswer named:@"Cancel" kind:AnswerCancel does:nil]];
    daisy_ask(self, on ? @"Play from the zip?" : @"Unpack the game?", on ? @"The unpacked copy of the large files is removed, and the game reads them from the zip instead. Your saves stay." :
        [NSString stringWithFormat:@"The large files are copied out of the zip to this %@. The game then no longer needs the zip.", device()], answers);
}
- (void)askToMove {
    if (nearby().what) { daisy_tell(self, @"One moment", @"A file is coming in from another device. Try again when it is here."); return; }
    _moving = YES;
    UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeFolder] asCopy:NO];
    p.delegate = self;
    [self presentViewController:p animated:YES completion:nil];
}
- (void)askToMoveBack {
    __weak typeof(self) weak = self;
    daisy_ask(self, [NSString stringWithFormat:@"Move back to this %@?", device()], [NSString stringWithFormat:@"%@ are copied here and checked. The copy at the old place is then removed.", sizeText(_movable)], @[
        [DaisyAnswer named:@"Move Back" kind:AnswerPlain does:^{ [weak moveTo:nil]; }], [DaisyAnswer named:@"Cancel" kind:AnswerCancel does:nil]]);
}
- (void)moveTo:(NSURL *)folder {
    __weak typeof(self) weak = self;
    DaisyGame *g = _game;
    __block NSString *stayed = nil, *drive = nil;
    BOOL idle = UIApplication.sharedApplication.idleTimerDisabled;
    UIApplication.sharedApplication.idleTimerDisabled = YES;                // many GB take longer than the screen stays on
    steps(self, @"Moving the game files", ^NSError *(DaisyProgress p) {
        NSError *e = nil;
        NSString *old = nil;
        BOOL scoped = [folder startAccessingSecurityScopedResource], ok = daisy_game_move(g, folder, &old, p, &e);
        if (scoped) [folder stopAccessingSecurityScopedResource];
        stayed = old;
        drive = [[DaisyGameSource alloc] initWithRoot:g.root].place;
        return ok ? nil : e;
    }, ^(NSError *e) {
        UIApplication.sharedApplication.idleTimerDisabled = idle;
        typeof(self) me = weak;
        if (!me) return;
        me->_zips = nil;
        [me look];
        [me again];
        if (e) { if (!stopped(e)) daisy_tell(me, @"The files were not moved", e.localizedDescription); }
        else daisy_tell(me, @"Game files moved", [NSString stringWithFormat:@"The game reads them from %@ now.%@%@", !folder ? [@"this " stringByAppendingString:device()] : [folder.lastPathComponent isEqual:@"File Provider Storage"] ? [@"On My " stringByAppendingString:device()] : folder.lastPathComponent,
            drive ? [NSString stringWithFormat:@" Connect %@ before you play.", drive] : @"", stayed ? [NSString stringWithFormat:@" The old copy, %@, could not be removed. You can delete it in Files.", stayed] : @""]);
    });
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)picker { (void)picker; _moving = NO; }
- (void)pick:(UTType *)type {
    _moving = NO;
    _streaming = type == UTTypeZIP && (_game.state != GameNeedsFiles || self.wants);
    UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[type] asCopy:NO];
    p.delegate = self;
    [self presentViewController:p animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)picker;
    NSURL *u = urls.firstObject;
    BOOL move = _moving;
    _moving = NO;
    if (u) dispatch_async(dispatch_get_main_queue(), ^{ if (move) [self moveTo:u]; else [self take:u streaming:self->_streaming]; });
}
- (void)take:(NSURL *)from streaming:(BOOL)streaming {
    __weak typeof(self) weak = self;
    DaisyGame *g = _game;
    if (nearby().what) { daisy_tell(self, @"One moment", @"A file is coming in from another device. Try again when it is here."); return; }
    __block BOOL unpacked = NO;
    steps(self, streaming ? @"Checking the zip" : @"Adding the game files", ^NSError *(DaisyProgress p) {
        return reading(from, ^NSError *(NSURL *u) {
            NSError *e = nil;
            BOOL un = NO, ok = daisy_game_import(g, u, streaming, &un, p, &e);
            unpacked = un;
            return ok ? nil : e;
        });
    }, ^(NSError *e) {
        typeof(self) me = weak;
        if (!me) return;
        me->_zips = nil;
        [me again];
        BOOL folder = NO;
        [fm() fileExistsAtPath:from.path isDirectory:&folder];
        if (e) { if (!stopped(e)) daisy_tell(me, @"That did not work", e.localizedDescription); }
        else if (unpacked) daisy_tell(me, @"Unpacked instead", @"This zip compresses its large files, so the game could not read from it. They are on this device now.");
        else if (!streaming && !folder) offerToDelete(me, from, @"Game files added", @"The game is ready to play.", nil);
    });
}
@end
/* A game's saves: a backup of them now, the ones there are, one from a file, and none. */
static NSString *dayAndTime(NSDate *d) { return [NSDateFormatter localizedStringFromDate:d dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterShortStyle]; }
static void restoreSaves(UIViewController *over, DaisyGame *g, DaisyBackup *b, dispatch_block_t then) {
    __weak UIViewController *weak = over;
    daisy_ask(over, [NSString stringWithFormat:@"Restore %@?", g.name], [NSString stringWithFormat:@"The saves and settings on this %@ are replaced with those from %@%@. What is here now is backed up first.", device(), dayAndTime(b.made),
        b.device.length ? [@" on the " stringByAppendingString:b.device] : @""], @[
        [DaisyAnswer named:@"Restore" kind:AnswerPlain does:^{
            if (!weak) return;
            steps(weak, @"Restoring the saves", ^NSError *(DaisyProgress p) { NSError *e = nil; return daisy_saves_restore(g, b.file, p, &e) ? nil : e; }, ^(NSError *e) {
                if (then) then();
                if (e && stopped(e)) return;
                if (e) daisy_tell(weak, @"That did not work", e.localizedDescription); else daisy_tell(weak, @"Saves restored", [NSString stringWithFormat:@"They are there the next time you play %@.", g.name]);
            });
        }], [DaisyAnswer named:@"Cancel" kind:AnswerCancel does:nil]]);
}
@interface DaisySavesPage : DaisyRows <UIDocumentPickerDelegate>
@property(nonatomic) DaisyGame *game;
@end
@implementation DaisySavesPage
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Saves and Backups";
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(look) name:UIApplicationDidBecomeActiveNotification object:nil];
    [self look];
}
- (void)look {
    __weak typeof(self) weak = self;
    DaisyRow *now = [DaisyRow named:@"Back Up Now" detail:nil symbol:@"plus.circle.fill" does:^{ [weak backUp]; }];
    now.strong = YES;
    NSMutableArray *groups = [NSMutableArray arrayWithObject:@[@"", @[now], @"Keeps everything the game wrote, settings too, in one zip. It is in Transplant’s Saves folder in the Files app."]];
    NSMutableArray *kept = [NSMutableArray array];
    for (DaisyBackup *b in daisy_backups(_game.ident)) {
        NSString *more = b.why ?: b.device;
        DaisyRow *r = [DaisyRow named:dayAndTime(b.made) detail:more.length ? [NSString stringWithFormat:@"%@, %@", more, sizeText(b.size)] : sizeText(b.size) symbol:b.why ? @"clock.arrow.circlepath" : @"doc.zipper" does:^{ [weak open:b]; }];
        r.more = YES;
        [kept addObject:r];
    }
    if (kept.count) [groups addObject:@[@"Backups", kept, @"Choose one to restore it, or to send it to another device with AirDrop. Transplant makes one by itself before it restores or deletes saves, and keeps the last three of those."]];
    DaisyRow *file = [DaisyRow named:@"Restore from a File" detail:nil symbol:@"folder" does:^{ [weak pick]; }], *drop = [DaisyRow named:@"Delete Saves" detail:nil symbol:@"trash" does:^{ [weak drop]; }];
    file.more = YES;
    drop.removes = YES;
    [groups addObject:@[@"", @[file, drop]]];
    self.groups = groups;
}
- (void)backUp {
    __weak typeof(self) weak = self;
    DaisyGame *g = _game;
    __block NSURL *made = nil;
    steps(self, @"Backing up", ^NSError *(DaisyProgress p) { NSError *e = nil; made = daisy_saves_keep(g, p, &e); return made ? nil : e; }, ^(NSError *e) {
        typeof(self) me = weak;
        [me look];
        if (!me || (e && stopped(e))) return;
        if (e) { daisy_tell(me, @"No backup was made", e.localizedDescription); return; }
        daisy_ask(me, @"Saves backed up", [NSString stringWithFormat:@"To play on with them on another device, send the backup there with AirDrop and open it with Transplant. %@ has to be in the library there.", g.name], @[
            [DaisyAnswer named:@"Send" kind:AnswerPlain does:^{ [weak send:made]; }], [DaisyAnswer named:@"Done" kind:AnswerCancel does:nil]]);
    });
}
- (void)send:(NSURL *)zip { install(self, [self from], zip); }
- (void)open:(DaisyBackup *)b {
    __weak typeof(self) weak = self;
    daisy_choose(self, self.from, dayAndTime(b.made), b.why.length ? [NSString stringWithFormat:@"%@, %@", b.why, sizeText(b.size)] : [NSString stringWithFormat:@"From the %@, %@", b.device, sizeText(b.size)], @[
        [DaisyAnswer named:@"Restore" kind:AnswerPlain does:^{ typeof(self) me = weak; if (me) restoreSaves(me, me.game, b, ^{ [weak look]; }); }],
        [DaisyAnswer named:@"Send" kind:AnswerPlain does:^{ [weak send:b.file]; }],
        [DaisyAnswer named:@"Delete Backup" kind:AnswerRemoves does:^{
            if (weak) daisy_ask(weak, @"Delete this backup?", @"The saves you play with stay. This cannot be undone.", @[[DaisyAnswer named:@"Keep" kind:AnswerCancel does:nil],
                [DaisyAnswer named:@"Delete Backup" kind:AnswerRemoves does:^{ [fm() removeItemAtURL:b.file error:nil]; [weak look]; }]]); }],
        [DaisyAnswer named:@"Cancel" kind:AnswerCancel does:nil]]);
}
- (void)drop {
    __weak typeof(self) weak = self;
    DaisyGame *g = _game;
    daisy_ask(self, [NSString stringWithFormat:@"Delete the saves of %@?", g.name], @"The game starts from the beginning, with its first settings. A backup is made first and stays in the list here.", @[
        [DaisyAnswer named:@"Cancel" kind:AnswerCancel does:nil],
        [DaisyAnswer named:@"Delete Saves" kind:AnswerRemoves does:^{
            __block NSUInteger left = 0;
            if (weak) steps(weak, @"Deleting the saves", ^NSError *(DaisyProgress p) { NSError *e = nil; return daisy_saves_delete(g, &left, p, &e) ? nil : e; }, ^(NSError *e) {
                [weak look];
                if (!weak || (e && stopped(e))) return;
                if (e) daisy_tell(weak, @"That did not work", e.localizedDescription);
                else daisy_tell(weak, @"Saves deleted", left ? [NSString stringWithFormat:@"%lu that came with the game and that it changed %@. Transplant has no zip to get the original from.", (unsigned long)left, left == 1 ? @"file stays as it is" : @"files stay as they are"]
                    : @"The backup made just now has them, if you want them back.");
            });
        }]]);
}
- (void)pick {
    UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeZIP] asCopy:YES];
    p.delegate = self;
    [self presentViewController:p animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)picker;
    NSURL *u = urls.firstObject;
    if (!u) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        DaisyBackup *b = daisy_backup_of(u);
        if (!b) daisy_tell(self, @"This is not a backup", [NSString stringWithFormat:@"%@ was not made by Transplant’s Back Up Now.", u.lastPathComponent]);
        else if (![b.ident isEqual:self.game.ident]) daisy_tell(self, @"This is from another game", [NSString stringWithFormat:@"It has the saves of %@.", b.title]);
        else restoreSaves(self, self.game, b, ^{ [self look]; });
    });
}
@end
/* A zip that was opened with Transplant, from AirDrop or Files. It joins the backups, and the person says whether to use it now. */
static void takeSaves(UIViewController *over, NSURL *zip) {
    __block NSURL *kept = nil;
    during(over, @"Reading the backup", ^NSError *{
        return reading(zip, ^NSError *(NSURL *u) {
            if (!daisy_save_info(u)) return [NSError errorWithDomain:@"DaisySaves" code:2 userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"%@ is not a backup of saves. Add a game’s own zip on its page, under Game Files.", u.lastPathComponent]}];
            NSURL *folder = daisy_backups_folder();
            NSError *e = nil;
            if ([u.URLByDeletingLastPathComponent.URLByResolvingSymlinksInPath.path isEqual:folder.URLByResolvingSymlinksInPath.path]) { kept = u; return nil; }
            [fm() createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil];
            NSURL *to = [folder URLByAppendingPathComponent:u.lastPathComponent];
            for (int i = 2; [fm() fileExistsAtPath:to.path]; i++) {
                if ([fm() contentsEqualAtPath:u.path andPath:to.path]) { kept = to; break; }
                to = [folder URLByAppendingPathComponent:[NSString stringWithFormat:@"%@ %d.zip", u.lastPathComponent.stringByDeletingPathExtension, i]];
            }
            if (!kept && ![fm() copyItemAtURL:u toURL:to error:&e]) return e;
            kept = to;
            if ([u.URLByDeletingLastPathComponent.lastPathComponent isEqual:@"Inbox"]) [fm() removeItemAtURL:u error:nil];      // iOS put that copy there for this
            return nil;
        });
    }, ^(BOOL ok) {
        DaisyBackup *b = ok ? daisy_backup_of(kept) : nil;
        if (!b) return;
        DaisyGame *g = gameNamed(b.ident);
        fprintf(stderr, "Transplant saves: a backup of %s came in\n", b.ident.UTF8String);
        if (!g) daisy_tell(over, [NSString stringWithFormat:@"%@ is not here yet", b.title], @"The backup is kept. Add the game, then restore it on the game’s page under Saves and Backups.");
        else if ([g.ident isEqual:daisy_running()] && !daisy_running_ended()) daisy_tell(over, [NSString stringWithFormat:@"%@ is open", g.name], @"The backup is kept. Close the game, then restore it on the game’s page under Saves and Backups.");
        else restoreSaves(over, g, b, nil);
    });
}
static void gameFiles(UIViewController *over, DaisyGame *game, dispatch_block_t closed) {
    DaisyFilesPage *p = [DaisyFilesPage new];
    p.game = game;
    sheetThen(over, p, closed);
}

// ---------------------------------------------------------------- buttons of the coloured screens

static UIButtonConfiguration *solid(NSString *title, NSString *symbol, UIColor *field, UIColor *ink) {
    UIButtonConfiguration *c = daisy_glass_main(ink, field);
    c.title = title;
    c.image = symbol ? [UIImage systemImageNamed:symbol] : nil;
    c.imagePadding = 10;
    c.contentInsets = NSDirectionalEdgeInsetsMake(15, 28, 15, 30);
    c.titleLineBreakMode = NSLineBreakByTruncatingTail;
    c.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *a) {
        NSMutableDictionary *m = [a mutableCopy];
        m[NSFontAttributeName] = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle3] scaledFontForFont:[UIFont systemFontOfSize:20 weight:UIFontWeightBold] maximumPointSize:30];
        return m;
    };
    return c;
}
static UIButtonConfiguration *second(NSString *title, UIColor *ink) {
    UIButtonConfiguration *c = daisy_glass_button(ink);
    c.title = title;
    c.titleLineBreakMode = NSLineBreakByTruncatingTail;
    c.contentInsets = NSDirectionalEdgeInsetsMake(15, 22, 15, 22);
    c.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *a) {
        NSMutableDictionary *m = [a mutableCopy];
        m[NSFontAttributeName] = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle3] scaledFontForFont:[UIFont systemFontOfSize:18 weight:UIFontWeightSemibold] maximumPointSize:28];
        return m;
    };
    return c;
}
static UIButton *button(id target, SEL does) {
    UIButton *b = [UIButton buttonWithConfiguration:UIButtonConfiguration.plainButtonConfiguration primaryAction:nil];
    b.preferredBehavioralStyle = UIBehavioralStylePad;
    [b addTarget:target action:does forControlEvents:UIControlEventTouchUpInside];
    return b;
}
static NSString *playSymbol(NSString *title) { return [@[@"Play", @"Resume"] containsObject:title] ? @"play.fill" : nil; }

/* What a coloured screen stands on: its picture, too soft to read, in the picture's own colour. */
@interface DaisyWash : UIView
- (void)picture:(UIImage *)image field:(UIColor *)field;
@end
@implementation DaisyWash { UIImageView *_soft; UIView *_tint; CAGradientLayer *_deep; __weak UIImage *_of; }
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.userInteractionEnabled = NO;
    self.clipsToBounds = YES;
    _soft = [UIImageView new];
    _soft.contentMode = UIViewContentModeScaleAspectFill;
    _tint = [UIView new];
    _deep = [CAGradientLayer layer];
    [self addSubview:_soft];
    [self addSubview:_tint];
    [self.layer addSublayer:_deep];
    return self;
}
- (void)picture:(UIImage *)image field:(UIColor *)field {
    self.backgroundColor = field;
    _tint.backgroundColor = [field colorWithAlphaComponent:.66];
    _deep.colors = @[(id)[daisy_darker(field, .7) colorWithAlphaComponent:0].CGColor, (id)[daisy_darker(field, .7) colorWithAlphaComponent:.7].CGColor];
    if (image == _of && _soft.image) return;
    _of = image;
    UIImage *small = nil;
    if (image) {
        UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat preferredFormat];
        f.scale = 1;
        f.opaque = YES;
        CGRect box = CGRectMake(0, 0, 96, 96);
        UIImage *less = [[[UIGraphicsImageRenderer alloc] initWithSize:box.size format:f] imageWithActions:^(UIGraphicsImageRendererContext *x) { (void)x; [image drawInRect:box]; }];
        CIImage *soft = [[CIImage imageWithCGImage:less.CGImage].imageByClampingToExtent imageByApplyingGaussianBlurWithSigma:14];
        CGImageRef made = [[CIContext context] createCGImage:soft fromRect:box];
        small = made ? [UIImage imageWithCGImage:made] : less;
        CGImageRelease(made);
    }
    _soft.image = small;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    _soft.frame = CGRectInset(self.bounds, -20, -20);
    _tint.frame = self.bounds;
    [CATransaction begin];
    CATransaction.disableActions = YES;
    _deep.frame = CGRectMake(0, self.bounds.size.height * .45, self.bounds.size.width, self.bounds.size.height * .55);
    [CATransaction commit];
}
@end
/* The controller's buttons, on glass because the lists run under them. */
@interface DaisyHintBar : UIView
@property(nonatomic, readonly) DaisyPadHints *hints;
- (CGSize)size;                                             /* nothing without a controller */
@end
@implementation DaisyHintBar { UIVisualEffectView *_glass; }
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.userInteractionEnabled = NO;
    _glass = daisy_glass_card(20);
    _hints = [DaisyPadHints new];
    [self addSubview:_glass];
    [_glass.contentView addSubview:_hints];
    return self;
}
- (CGSize)size { self.hidden = _hints.hidden; CGSize s = [_hints systemLayoutSizeFittingSize:UILayoutFittingCompressedSize]; return self.hidden ? CGSizeZero : CGSizeMake(s.width + 32, 40); }
- (void)layoutSubviews { [super layoutSubviews]; _glass.frame = self.bounds; _hints.frame = CGRectInset(self.bounds, 16, 8); }
@end
static void ring(UIView *v, BOOL on, UIColor *ink) {
    CALayer *old = nil;
    for (CALayer *l in v.layer.sublayers) if ([l.name isEqual:@"ring"]) old = l;
    [old removeFromSuperlayer];
    if (!on) return;
    CALayer *l = [CALayer layer];
    l.name = @"ring";
    l.frame = CGRectInset(v.bounds, -6, -6);
    l.cornerRadius = l.frame.size.height / 2;
    l.borderWidth = 3;
    l.borderColor = ink.CGColor;
    [v.layer addSublayer:l];
}

// ---------------------------------------------------------------- a game's page

@class DaisyShelf;
@interface DaisyGamePage : UIViewController <DaisyPadMenu, UIDocumentPickerDelegate, PHPickerViewControllerDelegate>
@property(nonatomic) DaisyGame *game;
@property(nonatomic, weak) DaisyShelf *shelf;
@end
@interface DaisyShelf : UIViewController <DaisyPadMenu, UICollectionViewDataSource, UICollectionViewDelegate>
@property(nonatomic, readonly) NSArray<DaisyGame *> *games;
@property(nonatomic, copy) dispatch_block_t chosen, resume;
@property(nonatomic) NSString *next, *said;                 /* play this at once; tell this at once */
- (void)look;
- (void)added:(NSString *)ident;                            /* nil: something else changed */
- (void)play:(DaisyGame *)game over:(UIViewController *)over;
- (DaisyGamePage *)pageOf:(DaisyGame *)game;
@end
/* The bar over a coloured screen is in its colours. */
static void dress(UIViewController *c, UIColor *ink) {
    UINavigationController *nav = c.navigationController;
    if (!nav) return;
    nav.overrideUserInterfaceStyle = c.overrideUserInterfaceStyle;
    nav.navigationBar.tintColor = ink;
}

static __weak DaisyShelf *shelfHere;

// ---------------------------------------------------------------- the first run

/* What is left until the first game runs. The guide and the empty shelf show the same step. A test shows them with made-up steps (PE2_ONBOARD). */
typedef NS_ENUM(int, DaisyStep) { StepPair, StepSign, StepSend, StepNone };
static NSNotificationName const shelfLooked = @"DaisyShelfLooked";          /* the shelf read the library again: a game or a certificate came or went */
static int demoDone = -1;                                   /* so many steps are done, in a test */
static void addGame(UIViewController *over);
static NSString *firstName(void) { for (DaisyGame *g in shelfGames()) if (!g.sample) return g.name; return demoDone > 2 ? @"Night Harbor" : nil; }
static NSString *macName(void) {
    if (demoDone >= 0) return demoDone ? @"MacBook Pro" : nil;
    NSString *any = nil;
    for (NSDictionary *m in nearby().macs) { if ([m[@"model"] hasPrefix:@"Mac"]) return m[@"name"]; any = any ?: m[@"name"]; }
    return any;
}
/* What the keychain said when the shelf last looked: a transfer asks many times a second. */
typedef NS_ENUM(int, DaisySigned) { SignedUnasked, SignedNot, SignedPast, SignedYes, SignedNeedless };
static DaisySigned signedNow;
static DaisySigned signedAs(void) {
    if (!signedNow) signedNow = !daisy_sign_team() ? SignedNeedless : !daisy_sign_name() ? SignedNot : expired() ? SignedPast : SignedYes;     // nobody signed a simulator's copy
    return signedNow;
}
static BOOL stepDone(DaisyStep s) {
    if (demoDone >= 0) return (int)s < demoDone;
    return s == StepPair ? macName() != nil : s == StepSign ? signedAs() >= SignedYes : firstName() != nil;
}
static DaisyStep nextStep(void) {                           // a game can come as a file too, and then nothing has to be paired
    return !stepDone(StepPair) && !stepDone(StepSend) ? StepPair : !stepDone(StepSign) ? StepSign : !stepDone(StepSend) ? StepSend : StepNone;
}
static void pairNow(UIViewController *over) { DaisyFromMac *p = [DaisyFromMac new]; p.once = YES; sheet(over, p); }
static UIColor *ownField(void) { return [UIColor colorWithRed:.07 green:.30 blue:.25 alpha:1]; }
static UIFont *scaled(UIFont *f, UIFontTextStyle style, CGFloat most) { return [[UIFontMetrics metricsForTextStyle:style] scaledFontForFont:f maximumPointSize:most]; }
static UILabel *words(UIFont *font, UIColor *color) {
    UILabel *l = [UILabel new];
    l.font = font;
    l.textColor = color;
    l.numberOfLines = 0;
    l.adjustsFontForContentSizeCategory = YES;
    return l;
}
static CGFloat tall(UIView *v, CGFloat width) { return ceil([v systemLayoutSizeFittingSize:CGSizeMake(width, 0) withHorizontalFittingPriority:UILayoutPriorityRequired verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height); }

/* Covers that come up from under the screen and settle into a fan. */
@interface DaisyFan : UIView
- (void)settle;
@end
@implementation DaisyFan { NSArray<UIView *> *_all; BOOL _up; }
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.userInteractionEnabled = NO;
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *name in @[@"Copper Skies", @"Green Acres", @"Night Harbor", @"Hollow Signal", @"Paper Moons"]) {
        UIView *v = [UIView new];
        v.layer.shadowOpacity = .4f;
        v.layer.shadowRadius = 18;
        v.layer.shadowOffset = CGSizeMake(0, 12);
        UIImageView *i = [[UIImageView alloc] initWithImage:daisy_drawn_cover(name, YES)];
        i.contentMode = UIViewContentModeScaleAspectFill;
        i.clipsToBounds = YES;
        i.layer.cornerCurve = kCACornerCurveContinuous;
        [v addSubview:i];
        [all addObject:v];
    }
    _all = all;
    for (NSNumber *i in @[@0, @4, @1, @3, @2]) [self addSubview:all[i.unsignedIntegerValue]];       // the middle one lies on top
    return self;
}
- (CGAffineTransform)place:(int)k up:(BOOL)up {            // k: from the middle
    CGAffineTransform turn = CGAffineTransformMakeRotation(k * (up ? .14 : .4));
    return up ? turn : CGAffineTransformConcat(turn, CGAffineTransformMakeTranslation(-k * 30, self.bounds.size.height + 120));
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize s = self.bounds.size;
    CGFloat h = MIN(MIN(s.height * .78, s.width / 1.45), 460), w = h / 1.5;       // on a phone the outer ones run off the screen
    for (int i = 0; i < 5; i++) {
        int k = i - 2;
        UIView *v = _all[(NSUInteger)i];
        v.bounds = CGRectMake(0, 0, w, h);
        v.center = CGPointMake(s.width / 2 + k * w * .62, s.height * .49 + k * k * h * .035);
        v.transform = [self place:k up:_up];
        v.subviews.firstObject.frame = v.bounds;            // an image view is as large as its picture until it is told
        v.subviews.firstObject.layer.cornerRadius = w * .08;
        v.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:v.bounds cornerRadius:w * .08].CGPath;
    }
}
- (void)settle {
    if (_up) return;
    _up = YES;
    BOOL still = UIAccessibilityIsReduceMotionEnabled();
    [@[@0, @4, @1, @3, @2] enumerateObjectsUsingBlock:^(NSNumber *n, NSUInteger order, BOOL *stop) {
        (void)stop;
        UIView *v = self->_all[n.unsignedIntegerValue];
        CGAffineTransform there = [self place:n.intValue - 2 up:YES];
        if (still) { v.transform = there; v.alpha = 0; [UIView animateWithDuration:.4 animations:^{ v.alpha = 1; }]; return; }
        [UIView animateWithDuration:.95 delay:.08 * order usingSpringWithDamping:.74 initialSpringVelocity:.3 options:UIViewAnimationOptionAllowUserInteraction animations:^{ v.transform = there; } completion:nil];
    }];
}
@end

/* One step: its number or a tick, and while it is open why it is needed and what to do. */
@interface DaisyStepCard : UIView
@property(nonatomic, readonly) UIButton *head;
@property(nonatomic, readonly) NSArray<UIButton *> *acts;
@property(nonatomic) BOOL open, done, chosen;               /* chosen: by a controller */
@property(nonatomic) UIView *extra;
- (void)state:(NSString *)state why:(NSString *)why how:(NSString *)how waits:(NSString *)waits;
- (void)acts:(NSArray<NSArray *> *)acts;                    /* @[title, symbol or "", what it does], the first is the main one */
@end
@implementation DaisyStepCard { UIImageView *_badge; UILabel *_title, *_state, *_why, *_how, *_waits; UIStackView *_all, *_wait, *_buttons; UIActivityIndicatorView *_spin; int _number; NSString *_shown; }
- (instancetype)initWithNumber:(int)number title:(NSString *)title {
    self = [super initWithFrame:CGRectZero];
    _number = number;
    UIColor *ink = UIColor.whiteColor, *quiet = [ink colorWithAlphaComponent:.86];
    self.layer.cornerRadius = 26;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.borderColor = ink.CGColor;
    _badge = [UIImageView new];
    _badge.contentMode = UIViewContentModeCenter;
    [_badge setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_badge setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    _title = words(scaled([UIFont systemFontOfSize:19 weight:UIFontWeightBold], UIFontTextStyleHeadline, 40), ink);
    _title.text = title;
    _state = words([UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline], quiet);
    UIStackView *name = [[UIStackView alloc] initWithArrangedSubviews:@[_title, _state]];
    name.axis = UILayoutConstraintAxisVertical;
    name.spacing = 2;
    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[_badge, name]];
    top.spacing = 14;
    top.alignment = UIStackViewAlignmentCenter;
    _why = words([UIFont preferredFontForTextStyle:UIFontTextStyleBody], ink);
    _how = words([UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline], quiet);
    _waits = words([UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline], ink);
    _spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _spin.color = ink;
    [_spin setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    _wait = [[UIStackView alloc] initWithArrangedSubviews:@[_spin, _waits]];
    _wait.spacing = 10;
    _buttons = [UIStackView new];
    _buttons.axis = UILayoutConstraintAxisVertical;
    _buttons.spacing = 10;
    _all = [[UIStackView alloc] initWithArrangedSubviews:@[top, _why, _how, _wait, _buttons]];
    _all.axis = UILayoutConstraintAxisVertical;
    _all.spacing = 12;
    [_all setCustomSpacing:16 afterView:_wait];
    _all.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_all];
    _head = [UIButton buttonWithType:UIButtonTypeCustom];
    _head.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_head];
    for (UILabel *l in @[_title, _state]) l.isAccessibilityElement = NO;                       // the button over them says both
    NSLayoutConstraint *foot = [_all.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-16];
    foot.priority = 999;
    [NSLayoutConstraint activateConstraints:@[[_all.topAnchor constraintEqualToAnchor:self.topAnchor constant:16], foot,
        [_all.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:18], [_all.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-18],
        [_head.topAnchor constraintEqualToAnchor:self.topAnchor], [_head.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_head.trailingAnchor constraintEqualToAnchor:self.trailingAnchor], [_head.bottomAnchor constraintEqualToAnchor:top.bottomAnchor constant:8]]];
    [self paint];
    return self;
}
- (void)paint {
    self.backgroundColor = [UIColor.whiteColor colorWithAlphaComponent:_open ? .15 : .07];
    self.layer.borderWidth = _chosen ? 3 : 0;
    UIImageSymbolConfiguration *size = [UIImageSymbolConfiguration configurationWithFont:scaled([UIFont systemFontOfSize:30 weight:UIFontWeightSemibold], UIFontTextStyleHeadline, 48)];
    _badge.image = [UIImage systemImageNamed:_done ? @"checkmark.circle.fill" : [NSString stringWithFormat:@"%d.circle%@", _number, _open ? @".fill" : @""] withConfiguration:size];
    _badge.tintColor = _done ? [UIColor colorWithRed:.50 green:.93 blue:.66 alpha:1] : UIColor.whiteColor;
    _head.accessibilityLabel = [NSString stringWithFormat:@"Step %d of 3. %@", _number, _title.text];
    _head.accessibilityValue = [NSString stringWithFormat:@"%@. %@", _done ? @"Done" : @"Not done", _state.text ?: @""];
    _head.accessibilityHint = _open ? nil : @"Shows what to do";
}
- (void)setOpen:(BOOL)open { if (open == _open) return; _open = open; [self paint]; }
- (void)setChosen:(BOOL)chosen { _chosen = chosen; [self paint]; }
- (void)setDone:(BOOL)done {
    if (done == _done) return;
    _done = done;
    [self paint];
    if (done && self.window && !UIAccessibilityIsReduceMotionEnabled()) [_badge addSymbolEffect:[NSSymbolBounceEffect effect]];
}
- (void)state:(NSString *)state why:(NSString *)why how:(NSString *)how waits:(NSString *)waits {
    void (^say)(UILabel *, UIView *, NSString *) = ^(UILabel *l, UIView *v, NSString *t) {
        if (t && ![l.text isEqual:t]) l.text = t;
        if (v.hidden != !t) v.hidden = !t;                  // a stack counts how often, so only a change is said
    };
    say(_state, _state, state);
    say(_why, _why, _open ? why : nil);
    say(_how, _how, _open ? how : nil);
    say(_waits, _wait, _open ? waits : nil);
    if (_wait.hidden) [_spin stopAnimating]; else [_spin startAnimating];
    [self paint];
}
- (void)acts:(NSArray<NSArray *> *)acts {
    NSMutableArray *titles = [NSMutableArray array];
    for (NSArray *a in acts) [titles addObject:a[0]];
    NSString *now = [titles componentsJoinedByString:@"\n"];
    if (_buttons.hidden != !acts.count) _buttons.hidden = !acts.count;
    if ([now isEqual:_shown]) return;                       // one that a finger is on stays the same
    _shown = now;
    for (UIView *v in _buttons.arrangedSubviews) [v removeFromSuperview];
    NSMutableArray *all = [NSMutableArray array];
    for (NSArray *a in acts) {
        UIButtonConfiguration *c = all.count ? second(a[0], UIColor.whiteColor) : solid(a[0], [a[1] length] ? a[1] : nil, ownField(), UIColor.whiteColor);
        c.titleLineBreakMode = NSLineBreakByWordWrapping;
        c.titleAlignment = UIButtonConfigurationTitleAlignmentCenter;
        void (^does)(UIView *) = a[2];
        UIButton *b = [UIButton buttonWithConfiguration:c primaryAction:nil];
        __weak UIButton *weak = b;
        [b addAction:[UIAction actionWithHandler:^(UIAction *x) { (void)x; does(weak); }] forControlEvents:UIControlEventTouchUpInside];
        [_buttons addArrangedSubview:b];
        [all addObject:b];
    }
    _acts = all;
}
- (void)setExtra:(UIView *)extra {
    if (extra == _extra) return;
    [_extra removeFromSuperview];
    _extra = extra;
    if (extra) [_all insertArrangedSubview:extra atIndex:4];
}
@end

/* What Transplant is, and then the three steps, which tick themselves. It lies over the whole library, once, and again from the settings. */
@interface DaisyGuide : UIViewController <DaisyPadMenu>
@property(nonatomic) BOOL steps, again;                     /* begins there; opened from the settings */
@end
@implementation DaisyGuide {
    DaisyWash *_wash;
    UIScrollView *_words, *_side;                           // side: beside the words, on a wide screen
    UILabel *_title, *_say;
    DaisyFan *_fan;
    UIStackView *_list;
    NSArray<DaisyStepCard *> *_cards;
    UIButton *_main, *_skip;
    DaisyHintBar *_hints;
    DaisyArrival *_arrival;
    DaisyStep _open, _next;
    __weak UIView *_on;                                     // what a controller has chosen
    BOOL _pad;
}
- (instancetype)init { self = [super init]; self.modalPresentationStyle = UIModalPresentationFullScreen; self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark; return self; }
- (BOOL)canBecomeFirstResponder { return YES; }
- (NSArray<UIKeyCommand *> *)keyCommands { return daisy_pad_keys(); }
- (void)viewDidLoad {
    [super viewDidLoad];
    UIColor *ink = UIColor.whiteColor;
    self.view.backgroundColor = ownField();
    self.view.tintColor = ink;
    _wash = [DaisyWash new];
    [_wash picture:daisy_drawn_cover(@"Night Harbor", NO) field:ownField()];
    _title = words(nil, ink);
    _title.accessibilityTraits = UIAccessibilityTraitHeader;
    _say = words(scaled([UIFont systemFontOfSize:18 weight:UIFontWeightRegular], UIFontTextStyleBody, 44), [ink colorWithAlphaComponent:.9]);
    _words = [UIScrollView new];
    _side = [UIScrollView new];
    for (UIScrollView *s in @[_words, _side]) { s.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever; s.showsHorizontalScrollIndicator = NO; }
    _words.clipsToBounds = NO;                              // the covers run past it
    _fan = [DaisyFan new];
    _main = button(self, @selector(mainPressed));
    _skip = button(self, @selector(finish));
    _hints = [DaisyHintBar new];
    _hints.hints.ink = ink;
    for (UIView *v in @[_wash, _side, _words, _main, _skip, _hints]) [self.view addSubview:v];
    [_words addSubview:_title];
    [_words addSubview:_say];
    NSMutableArray *cards = [NSMutableArray array];
    __weak typeof(self) weak = self;
    [@[@"Pair with your Mac", @"Add your signing certificate", @"Send a game"] enumerateObjectsUsingBlock:^(NSString *t, NSUInteger i, BOOL *stop) {
        (void)stop;
        DaisyStepCard *c = [[DaisyStepCard alloc] initWithNumber:(int)i + 1 title:t];
        [c.head addAction:[UIAction actionWithHandler:^(UIAction *x) { (void)x; [weak open:(DaisyStep)i]; }] forControlEvents:UIControlEventTouchUpInside];
        [cards addObject:c];
    }];
    _cards = cards;
    _list = [[UIStackView alloc] initWithArrangedSubviews:cards];
    _list.axis = UILayoutConstraintAxisVertical;
    _list.spacing = 12;
    _arrival = [[DaisyArrival alloc] initWithCard:NO over:self];
    _next = _open = nextStep();
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    for (NSNotificationName n in @[DaisyNearbyChanged, shelfLooked, UIApplicationDidBecomeActiveNotification]) [nc addObserver:self selector:@selector(news) name:n object:nil];
    [nc addObserver:self selector:@selector(padsChanged) name:@"DaisyPadsChanged" object:nil];
    [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class] withAction:@selector(look)];
    [self look];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self becomeFirstResponder];
    if (!_steps) [_fan settle];
    [self padsChanged];
}
- (void)padsChanged { if (daisy_pad_here() && !_on) [self choose:self.usual]; [self.view setNeedsLayout]; }

- (void)news {
    if (!_steps) return;
    DaisyStep was = _next;
    BOOL ticked = NO;
    for (int i = 0; i < 3; i++) if (!_cards[(NSUInteger)i].done && stepDone((DaisyStep)i)) {
        ticked = YES;
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, [_cards[(NSUInteger)i].head.accessibilityLabel stringByAppendingString:@". Done"]);
    }
    if (ticked) [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeSuccess];
    _next = nextStep();
    if (_next != was) _open = _next;                        // on to what is left
    if (_next != was || ticked) [self change]; else [self look];
}
- (void)open:(DaisyStep)s { if (s == _open) return; _open = s; [self change]; UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, _cards[s].head); }
- (void)change {                                            // a card grows and another one closes
    [UIView animateWithDuration:UIAccessibilityIsReduceMotionEnabled() ? 0 : .38 delay:0 usingSpringWithDamping:.9 initialSpringVelocity:0 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        [self look];
        [self->_list layoutIfNeeded];
        [self.view layoutIfNeeded];
    } completion:nil];
    if ((_on || daisy_pad_here()) && ![self.stops containsObject:(UIButton *)_on]) [self choose:self.usual];
}
- (void)look {
    NSString *mac = macName(), *game = firstName(), *here = device();
    BOOL ready = _next == StepNone;
    _title.font = scaled(heavy(_steps ? 30 : 34), UIFontTextStyleLargeTitle, _steps ? 46 : 52);
    _title.text = !_steps ? [NSString stringWithFormat:@"Your PC and Mac games, on this %@", here] : ready ? @"Ready to play" : @"Three steps, just once";
    _say.text = !_steps ? [NSString stringWithFormat:@"Your Mac prepares a game you own. Then it runs right here, with touch controls or a controller, also when the Mac is off."]
        : ready ? [NSString stringWithFormat:@"%@ is in your library.", game] : @"Each step ticks itself when it is done. You can stop at any time and go on later.";
    _main.configuration = _steps && !ready ? second(_again ? @"Close" : @"Do This Later", UIColor.whiteColor) : solid(!_steps ? @"Get Started" : _again ? @"Done" : @"Open Library", nil, ownField(), UIColor.whiteColor);
    _skip.configuration = second(_again ? @"Close" : @"Skip", UIColor.whiteColor);
    _skip.hidden = _steps;
    _hints.hints.hints = @[@[@(PressA), @"Choose"], @[@(PressB), _again ? @"Close" : _steps ? @"Later" : @"Skip"]];

    __weak typeof(self) weak = self;
    void (^pair)(UIView *) = ^(UIView *from) { (void)from; if (weak) pairNow(weak); };
    void (^sign)(UIView *) = ^(UIView *from) { if (weak) askCertificate(weak, from, ^{ [shelfHere look]; [weak news]; }); };
    void (^file)(UIView *) = ^(UIView *from) { (void)from; if (weak) addGame(weak); };
    for (int i = 0; i < 3; i++) { DaisyStepCard *c = _cards[(NSUInteger)i]; c.done = stepDone((DaisyStep)i); c.open = _open == i; }

    DaisyNearby *n = nearby();
    NSString *lost = n.unseen && demoDone < 0 ? n.problem : nil;                // the person said No to iOS, or Wi‑Fi is off
    NSArray *settle = @[@"Open Settings", @"gear", ^(UIView *from) { (void)from; openSettings(); }];
    DaisyStepCard *c = _cards[StepPair];
    [c state:c.done ? [@"Paired with " stringByAppendingString:mac] : c.open ? nil : @"So it can send games here"
         why:[NSString stringWithFormat:@"The Transplant app on your Mac turns a game you own into one that this %@ can run. Pairing lets it send games here over Wi‑Fi.", here]
         how:c.done ? @"Saves stay the same on both when Transplant is open on both." : lost ?: @"On your Mac, open Transplant and press + next to Devices. Then press Pair Now here." waits:nil];
    [c acts:!c.open || c.done ? @[] : lost ? @[settle, @[@"Pair Now", @"", pair]] : @[@[@"Pair Now", @"macbook.and.iphone", pair]]];

    BOOL needless = demoDone < 0 && signedAs() == SignedNeedless, old = demoDone < 0 && signedAs() == SignedPast;
    c = _cards[StepSign];
    [c state:needless ? @"Not needed for this copy of Transplant" : c.done ? @"Added. It stays on this device" : old ? @"The one you added has expired" : c.open ? nil : @"So Apple lets your games run"
         why:@"Apple lets an app run only when someone has signed it. Your certificate is that signature. With it, Transplant signs each game for you."
         how:c.done ? @"New games are signed by themselves." : old ? @"Certificates last for a limited time. Get the new one from the tool that installed Transplant." :
             [NSString stringWithFormat:@"Use the one that Transplant was installed with. SideStore can hand it over. Other tools export it as a file that ends in .p12, with a password. It never leaves this %@.", here] waits:nil];
    [c acts:!c.open || c.done ? @[] : @[@[@"Add Certificate", @"key.fill", sign]]];

    c = _cards[StepSend];
    BOOL comes = c.open && n.item && !c.done;
    c.extra = comes ? _arrival : nil;
    if (comes) [_arrival show];
    [c state:c.done ? [game stringByAppendingString:@" is here"] : c.open ? nil : comes ? nil : @"From your Mac, over Wi‑Fi"
         why:c.done ? @"Send more games the same way, whenever Transplant is open here." : @"On your Mac, choose a game in Transplant and press Send to iPhone or iPad. It then shows up in your library."
         how:c.done || comes ? nil : lost ?: @"A game file, which ends in .transplant, works too." waits:c.done || comes || lost ? nil : mac ? [@"Waiting for a game from " stringByAppendingString:mac] : nil];
    [c acts:!c.open || c.done || comes ? @[] : lost ? @[settle, @[@"Add a Game File", @"", file]] : mac ? @[@[@"Add a Game File", @"folder", file]] : @[@[@"Pair with Your Mac", @"macbook.and.iphone", pair], @[@"Add a Game File", @"", file]]];
    [self.view setNeedsLayout];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect all = self.view.bounds, safe = UIEdgeInsetsInsetRect(all, self.view.safeAreaInsets), fold = daisy_fold(self.view);
    CGFloat W = all.size.width, H = all.size.height, pad = MAX(20, W * .035), left = CGRectGetMinX(safe) + pad, right = CGRectGetMaxX(safe) - pad;
    BOOL bent = !CGRectIsNull(fold), across = bent && fold.size.width > fold.size.height, book = bent && !across, wide = book || (!across && W > H * 1.1), low = H < 500;
    if (!wide && right - left > 600) { left = (W - 600) / 2; right = left + 600; }
    CGFloat top = CGRectGetMinY(safe) + (low ? 10 : 20), end = H - MAX(self.view.safeAreaInsets.bottom, low ? 10 : 18);
    CGFloat w = (wide ? book ? CGRectGetMinX(fold) - 16 : W * (low ? .44 : .46) : right) - left;
    _wash.frame = all;

    CGSize hint = _hints.size, main = [_main sizeThatFits:CGSizeMake(w, 0)], skip = _skip.hidden ? CGSizeZero : [_skip sizeThatFits:CGSizeMake(w, 0)];
    BOOL beside = !_skip.hidden && main.width + 12 + skip.width <= w;
    CGFloat foot = main.height + (_skip.hidden || beside ? 0 : skip.height + 10) + (hint.height ? hint.height + 10 : 0);
    CGFloat title = ceil([_title sizeThatFits:CGSizeMake(w, 0)].height), say = ceil([_say sizeThatFits:CGSizeMake(w, 0)].height), text = title + 10 + say, gap = low ? 16 : 24;
    CGFloat room = end - top - foot - gap;                  // over the buttons
    CGFloat y = 0, begin = top;
    UIView *hero = _steps ? (UIView *)_list : _fan;
    [(_steps ? (UIView *)_fan : _list) removeFromSuperview];
    UIView *in = wide ? _steps ? _side : self.view : _words;
    if (hero.superview != in) { if (in == self.view) [in insertSubview:hero aboveSubview:_wash]; else [in addSubview:hero]; }
    CGFloat list = _steps ? tall(_list, wide ? right - (book ? CGRectGetMaxX(fold) + 16 : left + w + 32) : w) : 0;
    if (wide) {
        begin = top + MAX(0, (room - text) / 2);
        CGFloat x = book ? CGRectGetMaxX(fold) + 16 : left + w + 32;
        _side.hidden = !_steps;
        _side.frame = CGRectMake(x - 8, 0, right - x + 16, H);
        CGFloat space = MAX(top, (H - list) / 2);
        if (_steps) { _list.frame = CGRectMake(8, space, right - x, list); _side.contentSize = CGSizeMake(0, list + 2 * space); }
        else _fan.frame = CGRectMake(x - 16, 0, W - x + 16, H);
    } else {
        _side.hidden = YES;
        if (!_steps) {                                      // the covers take what the words leave, and go before them
            CGFloat fan = across ? CGRectGetMinY(fold) - top : MAX(MIN(room - text - 20, W * .95), 170);
            _fan.frame = CGRectMake(-left, 0, W, fan);
            y = across ? CGRectGetMaxY(fold) - top + 12 : MAX(fan + 20, room - text - (H > 1000 ? 60 : 0));
            if (!across) _fan.frame = CGRectMake(-left, MAX(0, (y - 20 - fan) / 2), W, fan);
        }
    }
    _words.frame = CGRectMake(left, begin, w, MIN(room, wide ? text : room));
    _title.frame = CGRectMake(0, y, w, title);
    _say.frame = CGRectMake(0, y + title + 10, w, say);
    y += text;
    if (_steps && !wide) { _list.frame = CGRectMake(0, y + 24, w, list); y += 24 + list + 12; }
    _words.contentSize = CGSizeMake(0, y);
    _words.clipsToBounds = y > _words.bounds.size.height + 1;       // what scrolls does not run under the buttons
    CGFloat at = wide ? CGRectGetMaxY(_words.frame) + gap : end - foot;
    _main.frame = CGRectMake(left, at, MIN(main.width, w), main.height);
    _skip.frame = beside ? CGRectMake(left + main.width + 12, at + (main.height - skip.height) / 2, skip.width, skip.height) : CGRectMake(left, at + main.height + 10, MIN(skip.width, w), skip.height);
    _hints.frame = CGRectMake(left, at + foot - hint.height, hint.width, hint.height);
    if (_steps) [_list layoutIfNeeded];                     // the rings need the sizes of the buttons
    for (UIButton *b in @[_main, _skip]) ring(b, b == _on, UIColor.whiteColor);
    for (DaisyStepCard *k in _cards) for (UIButton *b in k.acts) ring(b, b == _on, UIColor.whiteColor);
}

- (void)mainPressed {
    if (_steps) { [self finish]; return; }
    [prefs() setInteger:MAX(1, [prefs() integerForKey:guideKey]) forKey:guideKey];       // iOS can end the app while SideStore is in front: then it goes on here
    _steps = YES;
    _next = _open = nextStep();
    _on = nil;
    if (UIAccessibilityIsReduceMotionEnabled()) [UIView transitionWithView:self.view duration:.25 options:UIViewAnimationOptionTransitionCrossDissolve animations:^{ [self look]; [self.view layoutIfNeeded]; } completion:nil];
    else {
        UIView *gone = [_fan snapshotViewAfterScreenUpdates:NO];
        gone.frame = [self.view convertRect:_fan.bounds fromView:_fan];
        [self.view insertSubview:gone aboveSubview:_wash];
        [self look];
        [self.view layoutIfNeeded];
        [_cards enumerateObjectsUsingBlock:^(DaisyStepCard *c, NSUInteger i, BOOL *stop) {
            (void)stop;
            c.alpha = 0;
            c.transform = CGAffineTransformMakeTranslation(0, 60);
            [UIView animateWithDuration:.6 delay:.1 + .07 * i usingSpringWithDamping:.86 initialSpringVelocity:0 options:UIViewAnimationOptionAllowUserInteraction animations:^{ c.alpha = 1; c.transform = CGAffineTransformIdentity; } completion:nil];
        }];
        [UIView animateWithDuration:.32 animations:^{ gone.alpha = 0; gone.transform = CGAffineTransformMakeTranslation(0, -80); } completion:^(BOOL done) { (void)done; [gone removeFromSuperview]; }];
    }
    UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, _title);
    [self padsChanged];
}
- (void)finish {
    if (!_again) [prefs() setInteger:2 forKey:guideKey];
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (BOOL)accessibilityPerformEscape { [self finish]; return YES; }

- (NSArray<UIButton *> *)stops {
    NSMutableArray *all = [NSMutableArray array];
    for (DaisyStepCard *c in _steps ? _cards : @[]) if (c.open && c.acts.count && !c.done) [all addObjectsFromArray:c.acts]; else [all addObject:c.head];
    [all addObject:_main];
    if (!_skip.hidden) [all addObject:_skip];
    return all;
}
- (UIButton *)usual { DaisyStepCard *c = _steps && _open < StepNone ? _cards[_open] : nil; return c.acts.firstObject ?: _main; }
- (void)choose:(UIButton *)b {
    _on = b;
    for (DaisyStepCard *c in _cards) if (c.chosen != (c.head == b)) c.chosen = c.head == b;
    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
    for (UIScrollView *s in @[_words, _side]) if ([b isDescendantOfView:s]) [s scrollRectToVisible:CGRectInset([s convertRect:b.bounds fromView:b], 0, -24) animated:!UIAccessibilityIsReduceMotionEnabled()];
}
- (void)padPress:(DaisyPress)press {
    if (press == PressB) { [self finish]; return; }
    NSArray<UIButton *> *all = self.stops;
    NSUInteger i = _on ? [all indexOfObject:(UIButton *)_on] : NSNotFound;
    if (i == NSNotFound) { [self choose:self.usual]; if (press != PressA) return; i = [all indexOfObject:self.usual]; }
    if (press == PressA) [all[i] sendActionsForControlEvents:UIControlEventTouchUpInside];
    else if ((press == PressUp || press == PressLeft) && i) [self choose:all[i - 1]];
    else if ((press == PressDown || press == PressRight) && i + 1 < all.count) [self choose:all[i + 1]];
}
@end
static void openGuide(UIViewController *over, BOOL steps) {
    DaisyGuide *g = [DaisyGuide new];
    g.steps = steps;
    g.again = ![over isKindOfClass:DaisyShelf.class];
    [over presentViewController:g animated:g.again || steps completion:nil];
}

/* Before the first game: how to play, leave, and where the saves are. Every way out of it plays, since that is what was pressed. */
@interface DaisyFirstGame : UIViewController <DaisyPadMenu, UIAdaptivePresentationControllerDelegate>
@property(nonatomic) DaisyGame *game;                       /* nil: opened from the settings, to read it again */
@property(nonatomic, copy) dispatch_block_t play;
@end
@implementation DaisyFirstGame { UIScrollView *_scroll; UIStackView *_list; UIButton *_go; }
- (BOOL)canBecomeFirstResponder { return YES; }
- (NSArray<UIKeyCommand *> *)keyCommands { return daisy_pad_keys(); }
- (void)viewDidLoad {
    [super viewDidLoad];
    // Its own two colors: iOS turns the system's background into glass in a sheet, and the words on it and on the button fade.
    UIColor *paper = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) { return t.userInterfaceStyle == UIUserInterfaceStyleDark ? [UIColor colorWithWhite:.11 alpha:1] : [UIColor colorWithWhite:.99 alpha:1]; }];
    UIColor *print = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) { return [UIColor colorWithWhite:t.userInterfaceStyle == UIUserInterfaceStyleDark ? .98 : .06 alpha:1]; }];
    self.view.backgroundColor = paper;
    UIColor *ink = UIColor.whiteColor, *field = _game ? daisy_field(_game.cover, &ink) : ownField();
    BOOL pad = daisy_pad_here();
    UILabel *title = words(scaled(heavy(28), UIFontTextStyleTitle1, 44), UIColor.labelColor);
    title.text = _game ? @"Your first game" : @"Playing a game";
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    _list = [[UIStackView alloc] initWithArrangedSubviews:@[title]];
    _list.axis = UILayoutConstraintAxisVertical;
    _list.spacing = 20;
    NSString *here = device();
    for (NSArray *r in @[
        pad ? @[@"gamecontroller.fill", @"Your controller is ready", @"For touch, tap the gear at the top of the game. You can show, move or change the controls there."] :
              @[@"hand.tap.fill", @"Play by touch", @"Controls lie over the game. Tap the gear at the top to move them, hide them, or change to a trackpad and keys. A controller works too."],
        @[@"pause.fill", @"Pause or leave", pad ? @"Hold View and Menu together, then choose Back to Library. The game waits where you left it." : @"Tap the gear, then Back to Library. The game waits where you left it."],
        @[@"externaldrive.fill.badge.checkmark", @"Where your saves are", [NSString stringWithFormat:@"They stay on this %@, and paired devices keep the same ones. To make a backup, open the game’s page, then Saves and Backups.", here]]]) {
        UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:r[0] withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightSemibold]]];
        icon.contentMode = UIViewContentModeCenter;
        icon.tintColor = ink;
        icon.backgroundColor = field;
        icon.layer.cornerRadius = 13;
        icon.layer.cornerCurve = kCACornerCurveContinuous;
        [NSLayoutConstraint activateConstraints:@[[icon.widthAnchor constraintEqualToConstant:46], [icon.heightAnchor constraintEqualToConstant:46]]];
        UILabel *name = words([UIFont preferredFontForTextStyle:UIFontTextStyleHeadline], UIColor.labelColor), *what = words([UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline], [print colorWithAlphaComponent:.72]);
        name.text = r[1];
        what.text = r[2];
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[name, what]];
        text.axis = UILayoutConstraintAxisVertical;
        text.spacing = 3;
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, text]];
        row.spacing = 14;
        row.alignment = UIStackViewAlignmentTop;
        if (UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory)) { row.axis = UILayoutConstraintAxisVertical; row.alignment = UIStackViewAlignmentLeading; }
        [_list addArrangedSubview:row];
    }
    _scroll = [UIScrollView new];
    [_scroll addSubview:_list];
    [self.view addSubview:_scroll];
    _go = button(self, @selector(go));
    _go.configuration = solid(_game ? @"Play" : @"Done", _game ? @"play.fill" : nil, paper, print);
    [self.view addSubview:_go];
}
- (void)viewDidAppear:(BOOL)animated { [super viewDidAppear:animated]; [self becomeFirstResponder]; }
- (CGFloat)heightFor:(CGFloat)width { return 32 + tall(_list, MIN(width - 48, 560)) + 20 + [_go sizeThatFits:CGSizeZero].height + 16; }
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat W = self.view.bounds.size.width - safe.left - safe.right, H = self.view.bounds.size.height, w = MIN(W - 48, 560), x = safe.left + (W - w) / 2, h = [_go sizeThatFits:CGSizeZero].height, list = tall(_list, w);
    CGFloat foot = H - MAX(safe.bottom, 16) - h;
    _go.frame = CGRectMake(x, foot, w, h);
    _scroll.frame = CGRectMake(0, 0, self.view.bounds.size.width, foot - 12);
    _list.frame = CGRectMake(x, 32, w, list);
    _scroll.contentSize = CGSizeMake(0, list + 40);
    _scroll.alwaysBounceVertical = NO;
    ring(_go, daisy_pad_here(), UIColor.labelColor);
}
- (void)go { dispatch_block_t play = _play; _play = nil; [self dismissViewControllerAnimated:YES completion:play]; }
- (void)presentationControllerDidDismiss:(UIPresentationController *)c { (void)c; dispatch_block_t play = _play; _play = nil; if (play) play(); }
- (BOOL)accessibilityPerformEscape { [self go]; return YES; }
- (void)padPress:(DaisyPress)press {
    if (press == PressA || press == PressB || press == PressMenu) { [self go]; return; }
    CGFloat most = MAX(0, _scroll.contentSize.height - _scroll.bounds.size.height);
    if (press == PressUp || press == PressDown) [_scroll setContentOffset:CGPointMake(0, MIN(most, MAX(0, _scroll.contentOffset.y + (press == PressDown ? 120 : -120)))) animated:YES];
}
@end
static void showFirstGame(UIViewController *over, DaisyGame *game, dispatch_block_t play) {
    if (game) [prefs() setBool:YES forKey:firstKey];
    DaisyFirstGame *f = [DaisyFirstGame new];
    f.game = game;
    f.play = play;
    f.modalPresentationStyle = UIModalPresentationPageSheet;
    f.preferredContentSize = CGSizeMake(520, 560);
    __weak DaisyFirstGame *weak = f;
    UISheetPresentationController *s = f.sheetPresentationController;
    s.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"first" resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> c) {
        CGFloat w = weak.view.bounds.size.width;
        return MIN([weak heightFor:w > 200 ? w : 380], c.maximumDetentValue); }]];
    s.prefersEdgeAttachedInCompactHeight = YES;
    s.prefersGrabberVisible = YES;
    f.presentationController.delegate = f;
    [over presentViewController:f animated:YES completion:nil];
}

// ---------------------------------------------------------------- from one game to another

/* A process runs one game (ios/Library.h), so another one needs a new process. The app asks iOS for its own link more than once.
 * The first goes to this process, which ends on the answer; the next then finds no app that runs, and iOS starts it again. With
 * one request, or from an app that has left the screen, iOS does not (measured on iOS 27.2). Where it does not start again, the
 * app is closed, and does the same when the player opens it. */
extern int proc_pidpath(int pid, void *buffer, uint32_t size);
static BOOL canReopen(void) {
#if TARGET_OS_MACCATALYST
    return NO;
#else
    char path[4096] = {0};      // in LiveContainer the process is another app's, and the link would open that or nothing
    return proc_pidpath(getpid(), path, sizeof path) <= 0 || [@(path).stringByDeletingLastPathComponent.lastPathComponent isEqual:NSBundle.mainBundle.bundlePath.lastPathComponent];
#endif
}
static void reopen(DaisyGame *next) {
    if (next) {
        [prefs() setObject:next.ident forKey:nextKey];
        [prefs() setBool:YES forKey:firstKey];              // whoever changes games knows how to play: nothing comes before the next one
        [prefs() setObject:next.ident forKey:chosenKey];
    }
    [prefs() synchronize];
    fprintf(stderr, "Transplant library: closing, %s is next\n", next ? next.ident.UTF8String : "the library");
    fflush(NULL);
    if (!canReopen()) _exit(0);
    UIApplication *app = UIApplication.sharedApplication;
    for (int i = 0; i < 3; i++) [app openURL:[NSURL URLWithString:[ownScheme() stringByAppendingString:@"://open"]] options:@{} completionHandler:^(BOOL taken) {
        fprintf(stderr, "Transplant library: iOS %s\n", taken ? "opens it again" : "did not take the link");
        fflush(NULL);
        _exit(0);
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ _exit(0); });
}

/* The game's cover, name and Play, one under the other: over its list, or beside it. */
@implementation DaisyGamePage {
    DaisyRows *_rows;
    DaisyWash *_wash;
    UIView *_hero;
    UIImageView *_cover;
    UIView *_shade;                                         // the cover's shadow, which the cover itself would clip
    UILabel *_title, *_say;
    UIButton *_play;
    DaisyHintBar *_hints;
    UIColor *_field, *_ink;
    NSString *_size, *_told;
    BOOL _onPlay, _busy, _beside;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    UIColor *ink = nil;
    _field = daisy_field(_game.cover, &ink);
    _ink = ink;
    self.overrideUserInterfaceStyle = [ink isEqual:UIColor.blackColor] ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
    self.view.backgroundColor = _field;
    self.view.tintColor = ink;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    _wash = [DaisyWash new];
    [_wash picture:_game.backdrop ?: _game.cover field:_field];
    _hero = [UIView new];
    _shade = [UIView new];
    _shade.layer.shadowOpacity = .35f;
    _shade.layer.shadowRadius = 24;
    _shade.layer.shadowOffset = CGSizeMake(0, 14);
    _cover = [UIImageView new];
    _cover.contentMode = UIViewContentModeScaleAspectFill;
    _cover.clipsToBounds = YES;
    _cover.layer.cornerRadius = 20;
    _cover.layer.cornerCurve = kCACornerCurveContinuous;
    _cover.userInteractionEnabled = YES;
    _cover.isAccessibilityElement = YES;
    _cover.accessibilityLabel = @"Change Cover";
    _cover.accessibilityTraits = UIAccessibilityTraitButton;
    [_cover addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(coverTapped)]];
    _title = [UILabel new];
    _title.textColor = ink;
    _title.numberOfLines = 3;
    _title.adjustsFontSizeToFitWidth = YES;
    _title.minimumScaleFactor = .5;
    _title.accessibilityTraits = UIAccessibilityTraitHeader;
    _say = [UILabel new];
    _say.textColor = [ink colorWithAlphaComponent:.85];
    _say.numberOfLines = 0;
    _say.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    _say.adjustsFontForContentSizeCategory = YES;
    for (UILabel *l in @[_title, _say]) l.textAlignment = NSTextAlignmentCenter;
    _play = button(self, @selector(play));
    for (UIView *v in @[_shade, _cover, _title, _say, _play]) [_hero addSubview:v];
    _hints = [DaisyHintBar new];
    _hints.hints.ink = ink;
    _busy = nearby().what != nil;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(news) name:DaisyNearbyChanged object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(came:) name:coverCame object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(synced) name:DaisySyncChanged object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(look) name:DaisyControlsChanged object:nil];
    _rows = [DaisyRows new];
    _rows.ink = ink;
    __weak typeof(self) weak = self;
    _rows.scrolled = ^(CGFloat y) { (void)y; [weak name]; };
    _rows.above = ^BOOL(DaisyPress press) {
        typeof(self) me = weak;
        if (!me) return NO;
        if (press == PressUp) { me->_onPlay = YES; [me mark]; return YES; }
        if (press == PressA && me->_onPlay) { [me play]; return YES; }
        if (press == PressLeft || press == PressA) return YES;
        me->_onPlay = NO;
        [me mark];
        return NO;
    };
    [self.view addSubview:_wash];
    [self addChildViewController:_rows];
    [self.view addSubview:_rows.view];
    [_rows didMoveToParentViewController:self];
    [self setContentScrollView:_rows.tableView forEdge:NSDirectionalRectEdgeTop];
    if (@available(iOS 26.0, *)) _rows.tableView.topEdgeEffect.style = UIScrollEdgeEffectStyle.softStyle;
    [self.view addSubview:_hints];
    _onPlay = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(padsChanged) name:@"DaisyPadsChanged" object:nil];
    [self look];
    DaisyGame *g = _game;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *n = g.sample ? nil : usesText(g);
        dispatch_async(dispatch_get_main_queue(), ^{ typeof(self) me = weak; if (me) { me->_size = n; [me look]; } });
    });
}
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; dress(self, _ink); }
- (void)padsChanged { [self.view setNeedsLayout]; }
- (void)mark { ring(_play, _onPlay && daisy_pad_here(), _ink); }
/* The bar says the name once the large one has gone under it. */
- (void)name {
    BOOL gone = !_beside && _hero.window && [_title convertRect:_title.bounds toView:self.view].origin.y + _title.bounds.size.height < self.view.safeAreaInsets.top;
    NSString *now = gone ? _game.name : nil;
    if (now != self.navigationItem.title && ![now isEqual:self.navigationItem.title]) self.navigationItem.title = now;
}
- (UIButton *)choice:(NSArray *)names values:(NSArray<NSNumber *> *)values key:(NSString *)key {
    NSUInteger at = [values indexOfObject:@([_game.settings integerForKey:key])];
    return [self choice:names values:values at:at == NSNotFound ? 0 : at key:key];
}
- (UIButton *)choice:(NSArray *)names values:(NSArray<NSNumber *> *)values at:(NSUInteger)at key:(NSString *)key {
    NSUserDefaults *d = _game.settings;
    NSMutableArray *all = [NSMutableArray array];
    for (NSUInteger i = 0; i < names.count; i++) {
        UIAction *a = [UIAction actionWithTitle:names[i] image:nil identifier:nil handler:^(UIAction *x) { (void)x; [d setInteger:values[i].integerValue forKey:key]; }];
        a.state = i == at ? UIMenuElementStateOn : UIMenuElementStateOff;
        [all addObject:a];
    }
    UIButtonConfiguration *c = UIButtonConfiguration.plainButtonConfiguration;
    c.baseForegroundColor = [_ink colorWithAlphaComponent:.85];
    c.contentInsets = NSDirectionalEdgeInsetsMake(8, 8, 8, 0);
    UIButton *b = [UIButton buttonWithConfiguration:c primaryAction:nil];
    b.preferredBehavioralStyle = UIBehavioralStylePad;
    b.menu = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsSingleSelection children:all];
    b.showsMenuAsPrimaryAction = b.changesSelectionAsPrimaryAction = YES;
    b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentTrailing;
    b.frame = CGRectMake(0, 0, 130, 44);
    return b;
}
/* One of the app's own settings, the same for every game. A game reads it as it starts. */
- (DaisyRow *)shown:(NSString *)name symbol:(NSString *)symbol key:(NSString *)key live:(BOOL)live {
    DaisyRow *r = [DaisyRow named:name detail:live ? [prefs() boolForKey:key] ? @"On" : @"Off" : nil symbol:symbol does:nil];
    if (live) return r;
    UISwitch *s = [UISwitch new];
    s.on = [prefs() boolForKey:key];
    s.accessibilityLabel = name;
    [s addAction:[UIAction actionWithHandler:^(UIAction *a) { [prefs() setBool:((UISwitch *)a.sender).on forKey:key]; }] forControlEvents:UIControlEventValueChanged];
    r.control = s;
    return r;
}
- (void)look {
    __weak typeof(self) weak = self;
    DaisyGame *g = _game;
    BOOL here = [g.ident isEqual:daisy_running()], live = here && !daisy_running_ended();
    _cover.image = g.cover;
    _title.text = g.name;
    _say.text = g.sample ? [@"Sample game. " stringByAppendingString:stateText(g)] : stateText(g);
    _hints.hints.hints = @[@[@(PressA), @"Select"], @[@(PressY), playText(g)], @[@(PressB), @"Library"]];
    _play.configuration = solid(playText(g), playSymbol(playText(g)), _field, _ink);

    /* What a game reads only as it starts stays on the page while it runs, locked, and says so. */
    NSMutableArray *groups = [NSMutableArray array];
    DaisyRow *(^set)(NSString *, NSString *, NSString *, void (^)(void)) = ^(NSString *name, NSString *detail, NSString *symbol, void (^does)(void)) {
        DaisyRow *r = [DaisyRow named:name detail:detail symbol:symbol does:g.sample ? ^{ daisy_tell(weak, @"This is a sample", @"Add a game of your own to change this."); } : does];
        r.more = !live;
        if (live) { r.locked = YES; r.does = ^{ [weak locked:name]; }; }
        return r;
    };
    if (live) [groups addObject:@[@"Playing now", @[
        [DaisyRow named:@"Close Game" detail:nil symbol:@"xmark.circle" does:^{ [weak closeGame]; }]],
        [NSString stringWithFormat:@"%@ is open and waits for you. What has a lock can be changed after you close it.", g.name]]];
    {
        DaisyRow *rate = [DaisyRow named:@"Frame Rate" detail:nil symbol:@"speedometer" does:nil], *lines = [DaisyRow named:@"Highest Resolution" detail:nil symbol:@"aspectratio" does:nil];
        NSArray<NSNumber *> *sizes;
        NSInteger size;
        NSArray<NSString *> *names = daisy_line_names(&sizes, g.settings, &size);
        if (live) {
            NSInteger n = [g.settings integerForKey:@"DaisyFrameRate"];
            rate.detail = n >= DAISY_UNCAPPED ? @"Uncapped" : n ? [NSString stringWithFormat:@"%ld fps", (long)n] : @"Auto";
            lines.detail = names[size];
        } else {
            rate.control = [self choice:@[@"Auto", @"30 fps", @"40 fps", @"60 fps", @"120 fps", @"Uncapped"] values:@[@0, @30, @40, @60, @120, @(DAISY_UNCAPPED)] key:@"DaisyFrameRate"];
            lines.control = [self choice:names values:sizes at:size key:@"DaisyResolution"];
        }
        [groups addObject:@[@"Picture", g.macGame || (live && !daisy_lines_used()) ? @[rate] : @[rate, lines], live ? @"While you play, change this from inside the game: resume it and tap the gear, or hold View and Menu on a controller." :
            g.macGame ? @"Auto keeps the picture smooth and the device cool. Set the resolution in the game." : @"Auto keeps the picture smooth and the device cool. Many games have a resolution of their own. If one draws less than the highest you allow here, raise it in the game’s settings. A higher resolution needs more graphics power and memory."]];
        [groups addObject:@[@"Performance", @[[self shown:@"FPS Counter" symbol:@"number" key:@"DaisyPadFPS" live:live], [self shown:@"Performance Details" symbol:@"chart.xyaxis.line" key:@"DaisyPerfDetails" live:live],
            [self shown:@"Metal HUD" symbol:@"cpu" key:DaisyMetalHUDKey live:live]],
            @"Shown over the picture, in every game. Details say what limits the frame rate. The Metal HUD is Apple’s own and covers what the graphics chip does."]];
    }
    NSString *where = !g.external ? @"Inside the game" : g.state == GameNeedsFiles ? @"Not added yet" : g.zip ? [NSString stringWithFormat:@"%@%@", g.zip, g.place ? [@" on " stringByAppendingString:g.place] : @""] : [@"On this " stringByAppendingString:device()];
    if (g.macGame) {
        NSString *own = [g.settings stringForKey:daisyOptionsKey], *built = [g.settings stringForKey:daisyBuiltKey];
        if (!own && built) own = daisy_options_line(daisy_split_built(built));
        DaisyRow *start = set(@"Launch Options", own ? own.length ? own : @"None" : @"The game’s own", @"terminal", ^{ [weak options]; });
        [groups addObject:@[live ? @"Locked while playing" : @"Before you play", @[start], g.problem ?: live ? @"The game read these when it started." : @"A Mac game reads these when it starts."]];
    } else {
        NSString *own = [g.settings stringForKey:daisyOptionsKey], *built = [g.settings stringForKey:daisyBuiltKey];
        if (!own && built) own = daisy_options_line(daisy_split_built(built));
        DaisyMods *mods = g.sample ? nil : [[DaisyMods alloc] initWithRoot:g.root];
        NSUInteger on = mods.order.count, waiting = mods ? [mods pendingArchivesInDocuments:documents() error:nil].count : 0;
        NSMutableArray *start = [NSMutableArray arrayWithArray:@[
            set(@"Launch Options", own ? own.length ? own : @"None" : @"The game’s own", @"terminal", ^{ [weak options]; }),
            set(@"Mods", on ? [NSString stringWithFormat:@"%lu on", (unsigned long)on] : waiting ? [NSString stringWithFormat:@"%lu new", (unsigned long)waiting] : @"None", @"shippingbox", ^{ [weak mods]; })]];
        if (g.external && !g.problem) [start addObject:set(@"Game Files", where, @"doc.zipper", ^{ [weak files]; })];
        if (on && !daisy_running() && g.state == GameReady) [start addObject:[DaisyRow named:@"Play Once Without Mods" detail:nil symbol:@"play" does:^{ daisy_mod_skip_once(); [weak play]; }]];
        [groups addObject:@[live ? @"Locked while playing" : @"Before you play", start, g.problem ?: live ? @"The game read these when it started." : @"The game reads these when it starts."]];
    }
    {
        DaisyControlGame *pad = daisy_game_controls(g);
        DaisyRow *controls = [DaisyRow named:@"Controls" detail:g.sample ? @"Global" : daisy_controls_of(pad) symbol:@"hand.tap" does:g.sample ? ^{ daisy_tell(weak, @"This is a sample", @"Add a game of your own to change this."); } :
            ^{ if (weak) sheetThen(weak, daisy_controls_picker(pad), ^{ [weak look]; }); }];
        controls.more = YES;
        [groups addObject:@[@"On the screen", @[controls], pad.start && [pad.used.ident isEqual:pad.start] && pad.why ? pad.why : @"Global is the same for all games. A game can have another profile, or one of its own."]];
    }

    NSMutableArray *kept = [NSMutableArray array];
    if (!g.external && !g.problem) [kept addObject:[DaisyRow named:@"Game Files" detail:where symbol:@"internaldrive" does:nil]];
    if (_size) [kept addObject:[DaisyRow named:g.place ? @"Space Used" : [@"Space Used on This " stringByAppendingString:device()] detail:_size symbol:@"chart.pie" does:nil]];
    if (kept.count) [groups addObject:@[@"Storage", kept]];

    NSUInteger backups = g.sample ? 0 : daisy_backups(g.ident).count;
    DaisyRow *copies = set(@"Saves and Backups", backups == 1 ? @"1 backup" : backups ? [NSString stringWithFormat:@"%lu backups", (unsigned long)backups] : @"No backups", @"externaldrive.badge.timemachine", ^{ [weak saves]; });
    if (g.sample) [groups addObject:@[@"Saves", @[copies], @"Back up, restore, or send your saves to another device."]];
    else {
        BOOL split = syncIs(g) == SyncSplit, bad = syncIs(g) == SyncFailed;
        DaisyRow *sync = [DaisyRow named:split ? @"Saves Differ" : @"Synced" detail:live && !split ? @"After you close the game" : syncText(g) symbol:split || bad ? @"exclamationmark.triangle.fill" : @"arrow.triangle.2.circlepath" does:split && !live ?
            ^{ if (weak) chooseSaves(weak, weak.game, nil); } : ^{ if (weak) sheet(weak, [DaisyFromMac new]); }];
        sync.more = YES;
        sync.strong = split && !live;
        [groups addObject:@[@"Saves", @[sync, copies], live ? @"The game can write its saves while it is open. They go to your other devices once you close it." : syncNote(g)]];
    }

    DaisyRow *name = [DaisyRow named:@"Rename" detail:nil symbol:@"pencil" does:g.sample ? ^{ daisy_tell(weak, @"This is a sample", @"Add a game of your own to change this."); } : ^{ [weak rename]; }];
    DaisyRow *art = [DaisyRow named:@"Change Cover" detail:nil symbol:@"photo" does:^{ typeof(self) me = weak; if (me) [me coverFrom:me->_rows.from]; }];
    name.more = art.more = YES;
    [groups addObject:@[@"Name and Cover", @[name, art], @"Your other devices show the same name and cover."]];

    NSMutableArray *last = [NSMutableArray array];
    DaisyRow *update = [DaisyRow named:@"Update from Another Device" detail:nil symbol:@"arrow.down.circle" does:g.sample || here ? nil : ^{ if (weak) sheet(weak, [DaisyFromMac new]); }];
    update.more = !g.sample && !here;
    if (here) { update.detail = @"After you close the game"; update.locked = live; }
    [last addObject:update];
    if (!g.sample && !g.problem) {
        DaisyRow *send = [DaisyRow named:@"Send to Another Device" detail:nil symbol:@"paperplane" does:^{ DaisySendTo *p = [DaisySendTo new]; p.game = weak.game; if (weak) sheetThen(weak, p, nil); }];
        send.more = !live;
        if (live) { send.detail = @"After you close the game"; send.locked = YES; send.does = nil; }
        [last addObject:send];
    }
    DaisyRow *remove = [DaisyRow named:@"Remove from Library" detail:nil symbol:@"minus.circle" does:here || g.sample ? nil : ^{ [weak remove]; }];
    remove.removes = !here && !g.sample;
    if (here) { remove.detail = @"After you close the game"; remove.locked = live; }
    [last addObject:remove];
    [groups addObject:@[@"", last, @"Removing a game keeps its files, saves and backups on this device. They are there again when you add it back."]];
    _rows.groups = groups;
    [self.view setNeedsLayout];
}
- (void)coverTapped { [self coverFrom:_cover]; }
- (void)coverFrom:(UIView *)from {
    __weak typeof(self) weak = self;
    NSMutableArray *ways = [NSMutableArray arrayWithArray:@[
        [DaisyAnswer named:@"Choose from Photos" kind:AnswerPlain does:^{ [weak photos]; }], [DaisyAnswer named:@"Choose from Files" kind:AnswerPlain does:^{ [weak pickCover]; }]]];
    if (_game.ownCover) [ways addObject:[DaisyAnswer named:@"Use the Original Cover" kind:AnswerPlain does:^{ typeof(self) me = weak; daisy_game_set_cover(me.game, nil); [nearby() coversChanged]; [me recolor]; }]];
    [ways addObject:[DaisyAnswer named:@"Cancel" kind:AnswerCancel does:nil]];
    daisy_choose(self, from, @"Change Cover", nil, ways);
}
- (void)rename {
    __weak typeof(self) weak = self;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Rename Game" message:@"Its files and saves stay as they are." preferredStyle:UIAlertControllerStyleAlert];
    a.overrideUserInterfaceStyle = self.traitCollection.userInterfaceStyle;
    __weak UIAlertController *asked = a;
    void (^call)(NSString *) = ^(NSString *to) {
        typeof(self) me = weak;
        if (!me) return;
        daisy_game_rename(me.game, to);
        [nearby() coversChanged];
        [me recolor];
    };
    [a addTextFieldWithConfigurationHandler:^(UITextField *f) {
        f.text = weak.game.name;
        f.placeholder = @"Name";
        f.clearButtonMode = UITextFieldViewModeAlways;
        f.autocapitalizationType = UITextAutocapitalizationTypeWords;
        f.returnKeyType = UIReturnKeyDone;
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    if (_game.ownName) [a addAction:[UIAlertAction actionWithTitle:@"Use Original Name" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { (void)x; call(@""); }]];
    UIAlertAction *ok = [UIAlertAction actionWithTitle:@"Rename" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        (void)x;
        NSString *to = [asked.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (to.length) call(to);
    }];
    [a addAction:ok];
    a.preferredAction = ok;
    [self presentViewController:a animated:YES completion:nil];
}
- (void)synced {                                            // often the same as before: the list is only made again if it says something else
    NSString *now = [syncText(_game) stringByAppendingFormat:@"%@|%@|%@", syncNote(_game), [_game.settings stringForKey:daisyOptionsKey], [DaisySync.shared statusOf:_game.ident].last];
    if ([now isEqual:_told]) return;
    _told = now;
    [self look];
}
- (void)news {                                              // a new version or its files came from another device
    BOOL was = _busy;
    _busy = nearby().what != nil;
    DaisyGame *g = was && !_busy && !_game.sample ? gameNamed(_game.ident) : nil;
    if (!g) return;
    __weak typeof(self) weak = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        DaisyGameState state = daisy_game_state(g);
        dispatch_async(dispatch_get_main_queue(), ^{ g.state = state; weak.game = g; [weak look]; });
    });
}
- (void)came:(NSNotification *)n {                          // the Mac's cover
    DaisyGame *g = [n.object isEqual:_game.ident] ? gameNamed(_game.ident) : nil;
    if (!g) return;
    g.state = _game.state; g.zip = _game.zip; g.place = _game.place;
    _game = g;
    if (self.presentedViewController || self.transitionCoordinator || self.navigationController.topViewController != self) [self look]; else [self recolor];
}
- (void)recolor {                                           // a new cover, a new colour: the page is made again
    UINavigationController *nav = self.navigationController;
    [_shelf look];
    if (nav.topViewController != self) return;
    [nav setViewControllers:@[_shelf, [_shelf pageOf:_game]] animated:NO];
}
/* Puts the hero in this width and says how high it is. most: what there is, or 0 where it can be scrolled. */
- (CGFloat)heroIn:(CGFloat)w most:(CGFloat)most {
    CGFloat in = MIN(w - 40, 460), x = (w - in) / 2;
    _title.font = heavy(MIN(MAX(w * .075, 24), 40));
    CGFloat title = MIN([_title sizeThatFits:CGSizeMake(in, 0)].height, _title.font.lineHeight * 3), say = [_say sizeThatFits:CGSizeMake(in, 0)].height;
    CGSize play = [_play sizeThatFits:CGSizeMake(in, 0)];
    CGFloat words = title + 6 + say + 20 + play.height, cover = MIN(300, w * .72);
    if (most) cover = MIN(MIN(420, w * 1.2), most - words - 44);
    _cover.hidden = _shade.hidden = cover < 90;
    if (_cover.hidden) cover = 0;
    CGFloat all = words + (cover ? cover + 20 : 0), y = most ? MAX(0, (most - all) / 2) : 8;
    _cover.frame = _shade.frame = CGRectMake((w - cover / 1.5) / 2, y, cover / 1.5, cover);
    _shade.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:_shade.bounds cornerRadius:20].CGPath;
    if (cover) y += cover + 20;
    _title.frame = CGRectMake(x, y, in, title);
    _say.frame = CGRectMake(x, y + title + 6, in, say);
    CGFloat pw = MIN(in, MAX(play.width, 260));
    _play.frame = CGRectMake((w - pw) / 2, y + title + 6 + say + 20, pw, play.height);
    return CGRectGetMaxY(_play.frame) + 18;
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect all = self.view.bounds, safe = UIEdgeInsetsInsetRect(all, self.view.safeAreaInsets), fold = daisy_fold(self.view);
    CGFloat W = all.size.width, H = all.size.height;
    BOOL bent = !CGRectIsNull(fold), across = bent && fold.size.width > fold.size.height;       // across: the lower half lies on the table
    BOOL beside = bent || (W > H && W > 640);
    _wash.frame = all;
    if (beside != _beside || !_hero.superview) {
        _beside = beside;
        _rows.tableView.tableHeaderView = nil;
        [_hero removeFromSuperview];
        if (beside) [self.view insertSubview:_hero belowSubview:_hints];
    }
    CGRect rows = all;
    if (beside) _hero.bounds = CGRectZero;
    if (across) {
        _hero.frame = CGRectMake(0, CGRectGetMinY(safe), W, CGRectGetMinY(fold) - CGRectGetMinY(safe));
        rows = CGRectMake(0, CGRectGetMaxY(fold), W, H - CGRectGetMaxY(fold));
    } else if (beside) {
        CGFloat column = bent ? CGRectGetMinX(fold) - CGRectGetMinX(safe) : MIN(MAX(safe.size.width * .38, 260), 460), x = bent ? CGRectGetMaxX(fold) : CGRectGetMinX(safe) + column;
        _hero.frame = CGRectMake(CGRectGetMinX(safe), CGRectGetMinY(safe), column, safe.size.height);
        rows = CGRectMake(x, 0, W - x, H);
    }
    _rows.view.frame = rows;
    if (beside) [self heroIn:_hero.bounds.size.width most:_hero.bounds.size.height];
    else {
        CGFloat h = [self heroIn:safe.size.width most:0];
        if (_rows.tableView.tableHeaderView != _hero || fabs(_hero.bounds.size.height - h) > .5 || _hero.bounds.size.width != W) {
            _hero.frame = CGRectMake(0, 0, W, h);
            _hero.bounds = CGRectMake(-CGRectGetMinX(safe), 0, W, h);      // in the middle of the rows, which keep clear of a bar at one side
            _rows.tableView.tableHeaderView = _hero;
        }
    }
    CGSize hint = _hints.size;
    _hints.frame = CGRectMake(CGRectGetMaxX(safe) - hint.width - 16, H - MAX(self.view.safeAreaInsets.bottom, 12) - hint.height, hint.width, hint.height);
    _rows.additionalSafeAreaInsets = UIEdgeInsetsMake(0, 0, hint.height ? hint.height + 12 : 0, 0);
    [self mark];
    [self name];
}
- (void)locked:(NSString *)what {
    __weak typeof(self) weak = self;
    daisy_ask(self, [NSString stringWithFormat:@"%@ cannot change while %@ is open", what, _game.name], @"The game read this when it started. Close the game, then change it here before you play again.", @[
        [DaisyAnswer named:@"OK" kind:AnswerCancel does:nil], [DaisyAnswer named:@"Close Game" kind:AnswerRemoves does:^{ [weak closeGame]; }]]);
}
- (void)options {
    __weak typeof(self) weak = self;
    DaisyGame *g = _game;
    dispatch_block_t open = ^{
        DaisyOptionsPage *p = [DaisyOptionsPage new];
        p.game = g;
        if (weak) sheetThen(weak, p, ^{ [weak look]; });
    };
    /* The game itself says which options it was built with. One that was not opened yet has to be, if this process can. */
    if ([g.settings stringForKey:daisyBuiltKey] || daisy_running() || g.problem || (!g.ready && unsignedApp())) { open(); return; }
    steps(self, @"Reading the launch options", ^NSError *(DaisyProgress p) { (void)p; NSError *e = nil; daisy_game_load(g, &e); return e; }, ^(NSError *e) { (void)e; daisy_library_begin(); open(); });
}
- (void)mods { __weak typeof(self) weak = self; sheetThen(self, daisy_mod_controller(_game.root), ^{ [weak look]; }); }
- (void)saves {
    __weak typeof(self) weak = self;
    DaisySavesPage *p = [DaisySavesPage new];
    p.game = _game;
    sheetThen(self, p, ^{ [weak look]; });
}
- (void)files { __weak typeof(self) weak = self; gameFiles(self, _game, ^{ [weak look]; [weak.shelf look]; }); }
- (void)play { [_shelf play:_game over:self]; }
- (void)close { [self.navigationController popViewControllerAnimated:YES]; }
- (void)padPress:(DaisyPress)press { if (press == PressY) [self play]; else if (press == PressB || press == PressMenu) [self close]; else [_rows padPress:press]; }
- (BOOL)canBecomeFirstResponder { return YES; }
- (void)viewDidAppear:(BOOL)animated { [super viewDidAppear:animated]; [self becomeFirstResponder]; [self look]; }
- (NSArray<UIKeyCommand *> *)keyCommands { return daisy_pad_keys(); }
- (void)remove {
    __weak typeof(self) weak = self;
    daisy_choose(self, _rows.from, [NSString stringWithFormat:@"Remove %@?", _game.name], @"Its files and saves stay on this device and are there again when you add it back.", @[
        [DaisyAnswer named:@"Keep It" kind:AnswerCancel does:nil],
        [DaisyAnswer named:@"Remove from Library" kind:AnswerRemoves does:^{ typeof(self) me = weak; daisy_game_remove(me.game); [me.shelf look]; [me close]; }]]);
}
- (void)closeGame {
    daisy_ask(self, [NSString stringWithFormat:@"Close %@?", _game.name], canReopen() ? @"Anything the game has not saved is lost. Transplant restarts and shows your library." :
        @"Anything the game has not saved is lost. Transplant closes with it. Open it again to come back to your library.", @[
        [DaisyAnswer named:@"Keep Playing" kind:AnswerCancel does:nil],
        [DaisyAnswer named:@"Close Game" kind:AnswerRemoves does:^{ reopen(nil); }]]);
}
- (void)take:(UIImage *)image {
    if (!image) { daisy_tell(self, @"That is not a picture", @"Choose a JPEG, PNG or HEIC image."); return; }
    if (daisy_game_set_cover(_game, image)) { [nearby() coversChanged]; [self recolor]; } else daisy_tell(self, @"That did not work", @"The cover could not be saved.");
}
- (void)photos {
    PHPickerConfiguration *c = [PHPickerConfiguration new];
    c.filter = PHPickerFilter.imagesFilter;
    PHPickerViewController *p = [[PHPickerViewController alloc] initWithConfiguration:c];
    p.delegate = self;
    [self presentViewController:p animated:YES completion:nil];
}
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:^{
        NSItemProvider *item = results.firstObject.itemProvider;
        if (item) [item loadObjectOfClass:UIImage.class completionHandler:^(id<NSItemProviderReading> image, NSError *e) { (void)e; dispatch_async(dispatch_get_main_queue(), ^{ [self take:(UIImage *)image]; }); }];
    }];
}
- (void)pickCover {
    UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeImage] asCopy:YES];
    p.delegate = self;
    [self presentViewController:p animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)picker;
    UIImage *image = [UIImage imageWithContentsOfFile:urls.firstObject.path];
    dispatch_async(dispatch_get_main_queue(), ^{ [self take:image]; });
}
@end

// ---------------------------------------------------------------- the shelf

static UIWindow *window;                                    // the library's, while it is on the screen

@interface DaisyCoverCell : UICollectionViewCell
@end
@implementation DaisyCoverCell {
@public
    UIImageView *_image;
    UILabel *_chip;
    UIView *_ring;
    CAShapeLayer *_dash;
    UIColor *_ink;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    _ring = [UIView new];
    _ring.layer.cornerCurve = kCACornerCurveContinuous;
    _image = [UIImageView new];
    _image.clipsToBounds = YES;
    _image.layer.cornerRadius = 16;
    _image.layer.cornerCurve = kCACornerCurveContinuous;
    _chip = [UILabel new];
    _chip.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    _chip.textColor = UIColor.whiteColor;
    _chip.backgroundColor = [UIColor colorWithWhite:0 alpha:.62];
    _chip.textAlignment = NSTextAlignmentCenter;
    _chip.adjustsFontSizeToFitWidth = YES;
    _chip.clipsToBounds = YES;
    _dash = [CAShapeLayer layer];
    _dash.fillColor = nil;
    _dash.lineWidth = 2;
    _dash.lineDashPattern = @[@6, @5];
    [_image.layer addSublayer:_dash];
    for (UIView *v in @[_ring, _image, _chip]) [self.contentView addSubview:v];
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    _image.frame = self.contentView.bounds;
    _ring.frame = CGRectInset(self.contentView.bounds, -5, -5);
    _ring.layer.cornerRadius = 21;
    _dash.frame = _image.bounds;
    _dash.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(_image.bounds, 1, 1) cornerRadius:15].CGPath;
    _chip.font = [UIFont systemFontOfSize:_image.bounds.size.width < 90 ? 9 : 11 weight:UIFontWeightSemibold];
    CGFloat w = MIN([_chip sizeThatFits:CGSizeZero].width + (_image.bounds.size.width < 90 ? 12 : 16), _image.bounds.size.width - 6);
    _chip.frame = CGRectMake((_image.bounds.size.width - w) / 2, 8, w, 20);
    _chip.layer.cornerRadius = 10;
}
- (void)choose:(BOOL)on {
    _ring.layer.borderWidth = on ? 3 : 0;
    _ring.layer.borderColor = _ink.CGColor;
    self.contentView.transform = on ? CGAffineTransformIdentity : CGAffineTransformMakeScale(.9, .9);
    self.contentView.alpha = on ? 1 : .86;
    self.accessibilityTraits = UIAccessibilityTraitButton | (on ? UIAccessibilityTraitSelected : 0);
}
@end

@implementation DaisyShelf {
    NSArray<DaisyGame *> *_games;
    NSInteger _at;                              // in _games, or its count for the tile that adds one
    UIColor *_field, *_ink;
    DaisyWash *_wash;
    UIImageView *_art, *_mark;
    CAGradientLayer *_fade;
    UILabel *_brand, *_title, *_say;
    UIButton *_play, *_page;
    UIBarButtonItem *_add, *_gear;
    UICollectionView *_covers;
    UICollectionViewFlowLayout *_flow;
    DaisyHintBar *_hints;
    BOOL _busy, _sends, _awake, _asked;                     // a game comes in; one goes out; the screen stayed on before that; the person said to play anyway
    DaisyArrival *_arrival;
    NSString *_synced;
    DaisyStep _step;                                        // what an empty library asks for
    NSString *_got;                                         // the last file, to see that there is another
}
- (BOOL)canBecomeFirstResponder { return YES; }
- (NSArray<UIKeyCommand *> *)keyCommands { return daisy_pad_keys(); }
- (DaisyGame *)game { return _at < (NSInteger)_games.count ? _games[(NSUInteger)_at] : nil; }
- (void)viewDidLoad {
    [super viewDidLoad];
    _art = [UIImageView new];
    _art.contentMode = UIViewContentModeScaleAspectFill;
    _art.clipsToBounds = YES;
    _fade = [CAGradientLayer layer];
    _art.layer.mask = _fade;
    _wash = [DaisyWash new];
    _mark = [UIImageView new];
    _brand = [UILabel new];
    _brand.text = @"Transplant";
    _brand.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    _title = [UILabel new];
    _title.numberOfLines = 2;
    _title.adjustsFontSizeToFitWidth = YES;
    _title.minimumScaleFactor = .5;
    _title.accessibilityTraits = UIAccessibilityTraitHeader;
    _say = [UILabel new];
    _say.numberOfLines = 3;
    _say.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    _say.adjustsFontForContentSizeCategory = YES;
    _flow = [UICollectionViewFlowLayout new];
    _flow.scrollDirection = UICollectionViewScrollDirectionHorizontal;
    _covers = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:_flow];
    _covers.backgroundColor = UIColor.clearColor;
    _covers.showsHorizontalScrollIndicator = NO;
    _covers.clipsToBounds = NO;
    _covers.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    _covers.allowsFocus = NO;                               // the arrow keys come here instead
    _covers.dataSource = self;
    _covers.delegate = self;
    [_covers registerClass:DaisyCoverCell.class forCellWithReuseIdentifier:@"cover"];
    _hints = [DaisyHintBar new];
    _play = button(self, @selector(mainPressed));
    _page = button(self, @selector(pagePressed));
    for (UIView *v in @[_wash, _art, _title, _say, _covers, _play, _page, _hints]) [self.view addSubview:v];
    _add = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"plus"] style:UIBarButtonItemStylePlain target:self action:@selector(add)];
    _add.accessibilityLabel = @"Add a game";
    _gear = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"gearshape"] style:UIBarButtonItemStylePlain target:self action:@selector(settings)];
    _gear.accessibilityLabel = @"Settings";
    self.navigationItem.rightBarButtonItems = @[_gear, _add];
    UIStackView *brand = [[UIStackView alloc] initWithArrangedSubviews:@[_mark, _brand]];
    brand.spacing = 9;
    brand.alignment = UIStackViewAlignmentCenter;
    UIBarButtonItem *who = [[UIBarButtonItem alloc] initWithCustomView:brand];
    if (@available(iOS 26.0, *)) who.hidesSharedBackground = YES;
    self.navigationItem.leftBarButtonItem = who;
    self.navigationItem.backButtonTitle = @"Library";
    self.navigationItem.backButtonDisplayMode = UINavigationItemBackButtonDisplayModeMinimal;
    _arrival = [[DaisyArrival alloc] initWithCard:YES over:self];
    [self.view addSubview:_arrival];
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self selector:@selector(look) name:UIApplicationDidBecomeActiveNotification object:nil];
    [nc addObserver:self selector:@selector(padsChanged) name:@"DaisyPadsChanged" object:nil];
    [nc addObserver:self selector:@selector(news) name:DaisyNearbyChanged object:nil];
    [nc addObserver:self selector:@selector(look) name:coverCame object:nil];
    [nc addObserver:self selector:@selector(synced) name:DaisySyncChanged object:nil];
    nearby().open = YES;                                    // other devices can send while the library is on the screen
    [self look];
}
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; dress(self, _ink); }
- (void)news {
    DaisyNearby *n = nearby();
    BOOL busy = n.what != nil;
    BOOL was = !_arrival.hidden;
    _arrival.sends = !n.item && n.out;                      // what comes in goes before what goes out
    [_arrival show];
    BOOL sends = n.out && !n.out.over;
    if (sends != _sends) {
        if (sends && !_busy) _awake = UIApplication.sharedApplication.idleTimerDisabled;
        _sends = sends;
        UIApplication.sharedApplication.idleTimerDisabled = busy || sends || _awake;
        DaisySending *o = n.out;
        if (!sends && o) [[UINotificationFeedbackGenerator new] notificationOccurred:o.is == OutDone ? UINotificationFeedbackTypeSuccess : UINotificationFeedbackTypeError];
        if (!sends && o.is == OutDone) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (nearby().out == o) [nearby() clearOut]; });
    }
    if (!was && !_arrival.hidden && !UIAccessibilityIsReduceMotionEnabled()) {
        _arrival.alpha = 0;
        [UIView animateWithDuration:.25 animations:^{ self->_arrival.alpha = 1; }];
    }
    if (![n.last isEqual:_got]) {                           // a game is in the library before its files are here
        _got = n.last;
        if (n.last && busy && _busy) { _games = nil; [self look]; }
    }
    if (_games && !_games.count && !busy) [self show:NO];    // paired, or not to be found
    if (busy != _busy) {
        if (busy && !_sends) _awake = UIApplication.sharedApplication.idleTimerDisabled;
        UIApplication.sharedApplication.idleTimerDisabled = busy || _awake || sends;
        _busy = busy;
        if (!busy) {
            _games = nil;                                   // the new game is the chosen one
            [self look];
            BOOL fine = !n.problem && !n.held && n.item;
            if (n.item && !n.held) [[UINotificationFeedbackGenerator new] notificationOccurred:fine ? UINotificationFeedbackTypeSuccess : UINotificationFeedbackTypeError];
            if (fine) UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, [(n.item[@"title"] ?: n.last) stringByAppendingString:@" arrived"]);
            NSDictionary *item = n.item;
            if (fine && ![item[@"kind"] isEqual:@"app"]) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (nearby().item == item && !nearby().what && !nearby().held) [nearby() clear]; });
        }
    }
    [self.view setNeedsLayout];
}
- (void)synced {                                            // only what the covers and the words show
    NSMutableString *now = [NSMutableString string];
    for (DaisyGame *g in _games) [now appendFormat:@"%d", syncIs(g) == SyncSplit ? 2 : syncIs(g) == SyncComing || syncIs(g) == SyncWaiting];
    if ([now isEqual:_synced]) return;
    _synced = now;
    [_covers reloadData];
    [self show:NO];
}
- (void)padsChanged { [self.view setNeedsLayout]; }
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self becomeFirstResponder];
    NSString *said = _said, *play = _next;
    _said = nil;
    _next = nil;
    if (said) daisy_tell(self, @"The game closed", said);
    else if (play) { for (DaisyGame *g in _games) if ([g.ident isEqual:play]) { [self play:g over:self]; break; } }
    else if (!_games.count && [prefs() integerForKey:guideKey] < 2 && demoDone < 0 && !TARGET_OS_MACCATALYST && !getenv("PE2_PAD") && !self.navigationController.presentedViewController)
        openGuide(self, [prefs() integerForKey:guideKey] == 1);
}
/* Reads the library again and keeps the same game chosen. */
- (void)look {
    NSString *was = self.game.ident ?: [prefs() stringForKey:chosenKey];
    BOOL onAdd = _games && !self.game;
    signedNow = SignedUnasked;
    _games = demoDone >= 0 ? @[] : daisy_games([prefs() boolForKey:samplesKey]);
    _at = onAdd ? (NSInteger)_games.count : 0;
    for (NSUInteger i = 0; i < _games.count && !onAdd; i++) if ([_games[i].ident isEqual:was]) _at = (NSInteger)i;
    [_covers reloadData];
    [self show:NO];
    [nearby() coversChanged];                               // of a game that was added too
    [NSNotificationCenter.defaultCenter postNotificationName:shelfLooked object:nil];
    syncGames();
    NSArray<DaisyGame *> *all = _games;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{      // files and drives take a moment to look at
        NSMutableArray *states = [NSMutableArray array];
        for (DaisyGame *g in all) [states addObject:@(daisy_game_state(g))];
        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL news = NO;
            for (NSUInteger i = 0; i < all.count; i++) { news |= all[i].state != [states[i] intValue]; all[i].state = [states[i] intValue]; }
            if (news && all == self->_games) { [self->_covers reloadData]; [self show:NO]; }
        });
    });
}
- (void)show:(BOOL)moved {
    DaisyGame *g = self.game;
    UIColor *ink = nil;
    _field = g ? daisy_field(g.cover, &ink) : ownField();
    _ink = ink ?: UIColor.whiteColor;
    if (g) [prefs() setObject:g.ident forKey:chosenKey];
    self.overrideUserInterfaceStyle = [_ink isEqual:UIColor.blackColor] ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
    self.view.tintColor = _ink;
    if (self.navigationController.topViewController == self) dress(self, _ink);
    void (^paint)(void) = ^{
        self.view.backgroundColor = self->_field;
        [self->_wash picture:g.backdrop field:self->_field];
        self->_art.image = g ? g.backdrop : daisy_drawn_cover(@"Night Harbor", NO);      // as in the guide
    };
    if (moved && !UIAccessibilityIsReduceMotionEnabled()) [UIView transitionWithView:self.view duration:.28 options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction animations:paint completion:nil];
    else paint();
    _mark.image = daisy_mark(19, _ink);
    for (UILabel *l in @[_brand, _title]) l.textColor = _ink;
    _say.textColor = [_ink colorWithAlphaComponent:.88];
    BOOL empty = !g && !_games.count;
    NSString *say = @"Send one from the Transplant app on your Mac, or add a game file.", *main = @"Add Game";
    _title.text = g ? g.name : @"Add a game";
    if (empty) {                                            // the step that the guide would show too
        _step = MIN(nextStep(), StepSend);
        NSString *mac = macName();
        BOOL unseen = nearby().unseen && demoDone < 0;
        _title.text = @[@"Pair your Mac", @"Sign your games", @"Send a game"][(NSUInteger)_step];
        say = unseen ? nearby().problem : _step == StepPair ? @"The Transplant app on your Mac prepares games you own and sends them here over Wi‑Fi." :
            _step == StepSign ? @"Apple lets a game run only when it is signed. Your certificate is that signature. You add it once." :
            mac ? [NSString stringWithFormat:@"Waiting for a game from %@. In Transplant there, choose a game and press Send to iPhone or iPad.", mac] : say;
        main = unseen ? @"Open Settings" : @[@"Pair Now", @"Add Certificate", @"Add a Game File"][(NSUInteger)_step];
    }
    _say.text = g ? (g.sample ? [@"Sample game. " stringByAppendingString:stateText(g)] : stateText(g)) : say;
    _play.configuration = solid(g ? playText(g) : main, g ? playSymbol(playText(g)) : !empty ? @"plus" : nil, _field, _ink);
    _page.configuration = second(empty ? @"How It Works" : @"Game Page", _ink);
    _page.hidden = !g && !empty;
    _hints.hints.ink = _ink;
    _hints.hints.hints = g ? @[@[@(PressA), playText(g)], @[@(PressY), @"Game Page"], @[@(PressMenu), @"Settings"]] :
        empty ? @[@[@(PressA), main], @[@(PressY), @"How It Works"], @[@(PressMenu), @"Settings"]] : @[@[@(PressA), @"Add Game"], @[@(PressMenu), @"Settings"]];
    void (^mark)(void) = ^{
        for (DaisyCoverCell *cell in self->_covers.visibleCells) { cell->_ink = self->_ink; [cell choose:[self->_covers indexPathForCell:cell].item == self->_at]; }
    };
    if (moved) [UIView animateWithDuration:UIAccessibilityIsReduceMotionEnabled() ? 0 : .22 delay:0 options:UIViewAnimationOptionAllowUserInteraction animations:mark completion:nil]; else mark();
    [self.view setNeedsLayout];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect all = self.view.bounds, safe = UIEdgeInsetsInsetRect(all, self.view.safeAreaInsets), fold = daisy_fold(self.view);
    CGFloat W = all.size.width, H = all.size.height, pad = MAX(20, W * .035), left = CGRectGetMinX(safe) + pad, right = CGRectGetMaxX(safe) - pad;
    BOOL bent = !CGRectIsNull(fold), across = bent && fold.size.width > fold.size.height, book = bent && !across;
    BOOL wide = book || (!across && W > H * 1.1), low = H < 500;
    CGFloat top = CGRectGetMinY(safe) + 4, foot = MAX(self.view.safeAreaInsets.bottom, low ? 8 : 14);
    CGSize hint = _hints.size;
    CGRect bar = [self.view convertRect:self.navigationController.navigationBar.bounds fromView:self.navigationController.navigationBar];
    BOOL up = low && wide && !bent && hint.height && (W - hint.width) / 2 > MAX(CGRectGetMinX(safe), W - CGRectGetMaxX(safe)) + 130;       // a phone on its side has no height to spare: they go beside the bar's buttons
    CGFloat line = hint.height && !up ? hint.height + 6 : 0;
    CGFloat cover = MIN(MAX(H * (wide ? .25 : .19), 96), 250);
    if (across) cover = MAX(96, MIN(300, H - CGRectGetMaxY(fold) - line - foot - 52));      // the lower half is the covers'
    CGFloat band = cover + 28 + line + foot;                // the row of covers and what is under it
    _wash.frame = all;
    _covers.frame = CGRectMake(0, H - band, W, cover + 28);
    CGSize size = CGSizeMake(floor(cover / 1.5), cover);
    if (!CGSizeEqualToSize(_flow.itemSize, size)) { _flow.itemSize = size; [_flow invalidateLayout]; }
    CGFloat between = 8;
    if (book) {                                             // one of the gaps lies on the fold
        CGFloat reach = CGRectGetMidX(fold) - left;
        for (int k = (int)(reach / size.width); k > 0; k--) { CGFloat g = (reach - k * size.width) / (k - .5); if (g >= MAX(8, MIN(fold.size.width, 40))) { between = g; break; } }
    }
    _flow.minimumLineSpacing = between;
    _covers.contentInset = UIEdgeInsetsMake(0, left, 0, W - right);
    [self reveal:NO];
    _hints.frame = up ? CGRectMake((W - hint.width) / 2, CGRectGetMidY(bar) - hint.height / 2, hint.width, hint.height)
        : CGRectMake(right - hint.width, H - foot - hint.height, hint.width, hint.height);

    CGFloat half = book ? CGRectGetMinX(fold) - 12 : W * .5;                // where the words end when the picture is beside them
    CGFloat cw = wide ? MIN(420, right - (book ? CGRectGetMaxX(fold) + 12 : half + 12)) : MIN(460, right - left);
    _arrival.frame = CGRectMake(wide ? right - cw : left, top, cw, [_arrival heightFor:cw]);
    [self.view bringSubviewToFront:_arrival];

    CGFloat room = H - band;                                // over the covers
    CGFloat from = book ? CGRectGetMaxX(fold) : W * .40;
    if (wide) _art.frame = CGRectMake(from, 0, W - from, H);
    else _art.frame = CGRectMake(0, 0, W, across ? CGRectGetMinY(fold) : _games.count && !_page.hidden ? room * .86 : room * .5);
    [CATransaction begin];
    CATransaction.disableActions = YES;
    _fade.frame = _art.bounds;
    NSMutableArray *colors = [NSMutableArray array], *stops = [NSMutableArray array];
    for (int i = 0; i <= 12; i++) {                         // eased at both ends: a straight one shows where it begins
        CGFloat t = i / 12., a = t * t * (3 - 2 * t);
        [colors addObject:(id)[UIColor colorWithWhite:0 alpha:a].CGColor];
        [stops addObject:@(t * (across ? .3 : .72))];
    }
    _fade.colors = colors;
    _fade.locations = stops;
    _fade.startPoint = wide ? CGPointMake(0, .5) : CGPointMake(.5, 1);
    _fade.endPoint = wide ? CGPointMake(1, .5) : CGPointMake(.5, 0);
    [CATransaction commit];

    CGFloat w = (wide ? half : right) - left;
    _title.font = heavy(wide ? MIN(MAX(w * .11, 30), 68) : MIN(MAX(w * .105, 32), 64));
    CGFloat title = MIN([_title sizeThatFits:CGSizeMake(w, 0)].height, _title.font.lineHeight * 2.1), say = MIN([_say sizeThatFits:CGSizeMake(w, 0)].height, _say.font.lineHeight * 3 + 4);
    CGSize play = [_play sizeThatFits:CGSizeMake(w, 0)], page = [_page sizeThatFits:CGSizeZero];
    CGFloat gap = low ? 12 : 20;
    BOOL stack = !low && !_page.hidden && play.width + 12 + page.width > w;     // a phone on its side has no room under the first button
    CGFloat buttons = play.height + (stack ? page.height + 10 : 0), block = title + 6 + say + gap + buttons, least = top + (wide ? 0 : 52);
    if (across) room = CGRectGetMinY(fold);                 // and the upper one the words'
    if (least + block > room - 10) { title = MAX(_title.font.lineHeight * .9, room - 10 - least - (block - title)); block = title + 6 + say + gap + buttons; }
    CGFloat y = wide ? MAX(least, least + (room - least - block) * .5) : MAX(least, room - block - 14);
    _title.frame = CGRectMake(left, y, w, title);
    y += title + 6;
    _say.frame = CGRectMake(left, y, w, say);
    y += say + gap;
    _play.frame = CGRectMake(left, y, MIN(play.width, w), play.height);
    _page.frame = stack ? CGRectMake(left, y + play.height + 10, MIN(page.width, w), page.height) : CGRectMake(left + play.width + 12, y + (play.height - page.height) / 2, page.width, page.height);
}
- (void)reveal:(BOOL)animated {
    CGFloat step = _flow.itemSize.width + _flow.minimumLineSpacing, most = _covers.contentInset.left + (CGFloat)(_games.count + 1) * step + _covers.contentInset.right - _covers.bounds.size.width;
    CGFloat x = MIN(MAX(_at * step - _covers.bounds.size.width * .4, 0), MAX(0, most)) - _covers.contentInset.left;
    if (!_covers.isDragging && !_covers.isDecelerating) [_covers setContentOffset:CGPointMake(x, 0) animated:animated];
}

- (NSInteger)collectionView:(UICollectionView *)v numberOfItemsInSection:(NSInteger)s { (void)v; (void)s; return (NSInteger)_games.count + 1; }
- (UICollectionViewCell *)collectionView:(UICollectionView *)v cellForItemAtIndexPath:(NSIndexPath *)at {
    DaisyCoverCell *cell = [v dequeueReusableCellWithReuseIdentifier:@"cover" forIndexPath:at];
    DaisyGame *g = at.item < (NSInteger)_games.count ? _games[(NSUInteger)at.item] : nil;
    cell->_ink = _ink;
    cell->_image.image = g ? g.cover : [UIImage systemImageNamed:@"plus" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:28 weight:UIImageSymbolWeightMedium]];
    cell->_image.contentMode = g ? UIViewContentModeScaleAspectFill : UIViewContentModeCenter;
    cell->_image.tintColor = _ink;
    cell->_image.backgroundColor = g ? nil : [_ink colorWithAlphaComponent:.08];
    cell->_dash.hidden = g != nil;
    cell->_dash.strokeColor = [_ink colorWithAlphaComponent:.55].CGColor;
    cell->_chip.text = g ? chipText(g) : nil;
    cell->_chip.hidden = !cell->_chip.text;
    cell.accessibilityLabel = g ? g.name : @"Add a game";
    cell.accessibilityValue = g ? stateText(g) : nil;
    [cell setNeedsLayout];
    [cell choose:at.item == _at];
    return cell;
}
- (void)collectionView:(UICollectionView *)v didSelectItemAtIndexPath:(NSIndexPath *)at {
    (void)v;
    if (at.item == _at) { if (self.game) [self openPage]; else [self add]; }
    else [self choose:at.item];
}
- (void)choose:(NSInteger)i {
    i = MIN(MAX(i, 0), (NSInteger)_games.count);
    if (i == _at) return;
    _at = i;
    [self show:YES];
    [self.view layoutIfNeeded];
    [self reveal:!UIAccessibilityIsReduceMotionEnabled()];
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, [NSString stringWithFormat:@"%@. %@", _title.text, _say.text]);
}
- (void)padPress:(DaisyPress)press {
    if (press == PressLeft || press == PressRight) [self choose:_at + (press == PressRight ? 1 : -1)];
    else if (press == PressLB || press == PressRB) [self choose:press == PressRB ? (NSInteger)_games.count - 1 : 0];
    else if (press == PressA) [self mainPressed];
    else if (press == PressY) { if (!_page.hidden) [self pagePressed]; }
    else if (press == PressMenu) [self settings];
}
- (void)mainPressed {
    if (self.game) [self play:self.game over:self];
    else if (_games.count) [self add];
    else if (nearby().unseen && demoDone < 0) openSettings();
    else if (_step == StepPair) pairNow(self);
    else if (_step == StepSign) { __weak typeof(self) weak = self; askCertificate(self, _play, ^{ [weak look]; }); }
    else [self add];
}
- (void)pagePressed {
    if (self.game) [self openPage]; else openGuide(self, NO);
}
- (DaisyGamePage *)pageOf:(DaisyGame *)game {
    DaisyGamePage *p = [DaisyGamePage new];
    p.game = game;
    p.shelf = self;
    __weak typeof(self) weak = self;
    NSString *ident = game.ident;
    if (@available(iOS 18.0, *)) p.preferredTransition = [UIViewControllerTransition zoomWithOptions:nil sourceViewProvider:^UIView *(UIZoomTransitionSourceViewProviderContext *x) {
        (void)x;
        typeof(self) me = weak;                             // it grows out of its cover, and goes back into it
        DaisyCoverCell *cell = [me.game.ident isEqual:ident] ? (DaisyCoverCell *)[me->_covers cellForItemAtIndexPath:[NSIndexPath indexPathForItem:me->_at inSection:0]] : nil;
        return cell ? cell->_image : nil;
    }];
    return p;
}
- (void)openPage { if (self.navigationController.topViewController == self) [self.navigationController pushViewController:[self pageOf:self.game] animated:YES]; }
- (UIContextMenuConfiguration *)collectionView:(UICollectionView *)v contextMenuConfigurationForItemsAtIndexPaths:(NSArray<NSIndexPath *> *)all point:(CGPoint)point {
    (void)v; (void)point;
    NSInteger i = all.count == 1 ? all.firstObject.item : -1;
    if (i < 0 || i >= (NSInteger)_games.count) return nil;
    __weak typeof(self) weak = self;
    DaisyGame *g = _games[(NSUInteger)i];
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray *x) {
        (void)x;
        return [UIMenu menuWithTitle:g.name children:@[
            [UIAction actionWithTitle:playText(g) image:[UIImage systemImageNamed:playSymbol(playText(g)) ?: @"arrow.right.circle"] identifier:nil handler:^(UIAction *a) { (void)a; [weak choose:i]; if (weak) [weak play:g over:weak]; }],
            [UIAction actionWithTitle:@"Game Page" image:[UIImage systemImageNamed:@"info.circle"] identifier:nil handler:^(UIAction *a) { (void)a; [weak choose:i]; [weak openPage]; }]]];
    }];
}
- (void)add { addGame(self); }
- (void)added:(NSString *)ident {
    if (ident) { [prefs() setObject:ident forKey:chosenKey]; _games = nil; }
    [self look];
}
- (void)settings {
    DaisyAppSettings *s = [DaisyAppSettings new];
    __weak typeof(self) weak = self;
    s.changed = ^{ [weak look]; };
    sheet(self, s);
}

- (void)play:(DaisyGame *)game over:(UIViewController *)over {
    NSString *run = daisy_running();
    if (game.sample) { daisy_tell(over, @"This is a sample", @"It shows how a game looks in your library. Add a game of your own to play."); return; }
    if (nearby().what) {
        if (![nearby().step isEqual:@"Receiving"]) { daisy_tell(over, @"One moment", [NSString stringWithFormat:@"%@ is almost ready.", nearby().what.stringByDeletingPathExtension]); return; }
        __weak typeof(self) weak = self;
        daisy_ask(over, [NSString stringWithFormat:@"Interrupt %@?", nearby().what.stringByDeletingPathExtension], @"A game cannot come in while you play. What is here is kept, and it goes on when you are back in the library.", @[
            [DaisyAnswer named:@"Keep Receiving" kind:AnswerCancel does:nil],
            [DaisyAnswer named:@"Play" kind:AnswerPlain does:^{ nearby().open = NO; dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
                if (!nearby().what) [weak play:game over:over]; nearby().open = window != nil; }); }]]);
        return;
    }
    if ([run isEqual:game.ident] && !daisy_running_ended()) { if (_resume) _resume(); return; }
    if (game.problem) { daisy_tell(over, [game.name stringByAppendingString:@" needs an update"], game.problem); return; }
    if (!game.ready && unsignedApp()) {
        askCertificate(over, nil, ^{ [self look]; if ([over isKindOfClass:DaisyGamePage.class]) [(DaisyGamePage *)over look]; });
        return;
    }
    BOOL again = [run isEqual:game.ident] && daisy_running_spent();     // its runtime runs once in a process
    if (run && (again || ![run isEqual:game.ident])) {
        if (daisy_running_ended() && canReopen()) { reopen(game); return; }      // nothing is lost, so nothing is asked
        NSString *other = run;
        for (DaisyGame *g in _games) if ([g.ident isEqual:run]) other = g.name;
        daisy_ask(over, [NSString stringWithFormat:again ? @"Play %@ again?" : @"Switch to %@?", game.name], canReopen() ?
            [NSString stringWithFormat:@"%@ closes, and anything it has not saved is lost. Transplant restarts and %@ starts.", other, game.name] : daisy_running_ended() ?
            [NSString stringWithFormat:@"iOS runs one game each time Transplant opens. Transplant closes now. Open it again and %@ starts.", game.name] :
            [NSString stringWithFormat:@"%@ closes, and anything it has not saved is lost. Transplant closes with it. Open it again and %@ starts.", other, game.name], @[
            [DaisyAnswer named:daisy_running_ended() ? @"Not Now" : [@"Keep Playing " stringByAppendingString:other] kind:AnswerCancel does:nil],
            [DaisyAnswer named:[canReopen() ? @"Switch to " : again ? @"Close and Play " : @"Close and Switch to " stringByAppendingString:game.name] kind:AnswerRemoves does:^{ reopen(game); }]]);
        return;
    }
    if (game.state == GameReady && !TARGET_OS_MACCATALYST && ![prefs() boolForKey:firstKey] && !getenv("PE2_PAD")) {      // a test presses the buttons itself
        __weak typeof(self) weak = self;
        showFirstGame(over, game, ^{ [weak play:game over:over]; });
        return;
    }
    if (!_asked) {
        __weak typeof(self) weak = self;
        dispatch_block_t go = ^{ typeof(self) me = weak; if (!me) return; me->_asked = YES; [me play:game over:over]; me->_asked = NO; };
        DaisySyncStatus *s = [DaisySync.shared statusOf:game.ident];
        if (game.state == GameReady && s.is == SyncSplit) { chooseSaves(over, game, go); return; }
        if (game.state == GameReady && (s.is == SyncWaiting || s.is == SyncComing)) {
            daisy_ask(over, [@"Newer saves on " stringByAppendingString:s.name], s.is == SyncComing ? @"They are on their way and are here in a moment." :
                [NSString stringWithFormat:@"They come once %@ is closed on %@. If you play now, you go on from the saves on this %@, and Transplant asks later which ones to keep.", game.name, s.name, device()], @[
                [DaisyAnswer named:@"Wait" kind:AnswerCancel does:nil], [DaisyAnswer named:@"Play Anyway" kind:AnswerPlain does:go]]);
            return;
        }
    }
    if (game.state == GameNeedsFiles || game.state == GameDriveAway) { gameFiles(over, game, ^{ [self look]; if ([over isKindOfClass:DaisyGamePage.class]) [(DaisyGamePage *)over look]; }); return; }
    if (![DaisySync.shared hold:game.ident]) { daisy_tell(over, @"One moment", @"Saves are being put in place. Press Play again in a few seconds."); return; }
    __block BOOL ready = NO;
    steps(over, [@"Opening " stringByAppendingString:game.name], ^NSError *(DaisyProgress p) {
        NSError *e = nil;
        ready = daisy_game_ready(game, p, &e);
        return ready && daisy_game_load(game, &e) ? nil : e;
    }, ^(NSError *e) {
        if (!e) { if (self.chosen) self.chosen(); return; }
        [DaisySync.shared free:game.ident];
        if (stopped(e)) return;
        if (ready || !game.external) { daisy_tell(over, @"That did not work", e.localizedDescription); return; }
        daisy_ask(over, [game.name stringByAppendingString:@" needs its files"], e.localizedDescription, @[
            [DaisyAnswer named:@"Game Files" kind:AnswerPlain does:^{ gameFiles(over, game, ^{ [self look]; }); }], [DaisyAnswer named:@"Not Now" kind:AnswerCancel does:nil]]);
    });
}
@end

// ---------------------------------------------------------------- the window it is in

static dispatch_block_t whenChosen;
static NSString *howItEnded;
static NSArray<DaisyGame *> *shelfGames(void) { return shelfHere.games; }
static UIViewController *shelfOnTop(void) {
    UIViewController *top = window.rootViewController;
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
    return top;
}
static BOOL atRest(void) {
    UIViewController *top = shelfOnTop();                   // or the pages that a file is waited for on
    return top && (top == window.rootViewController || ([top isKindOfClass:UINavigationController.class] && [((UINavigationController *)top).topViewController isKindOfClass:DaisyFromMac.class]));
}
static void addGame(UIViewController *over) {
    DaisyAddGame *a = [DaisyAddGame new];
    a.added = ^(NSString *ident) { [shelfHere added:ident]; };
    sheet(over, a);
}
static DaisyShelf *shelfOver(UIWindow *over) {
    DaisyShelf *shelf = [DaisyShelf new];
    __weak UIWindow *game = over;
    dispatch_block_t away = ^{ nearby().open = NO; window.hidden = YES; window = nil; [game makeKeyWindow]; };
    shelf.chosen = ^{ away(); whenChosen(); };
    shelf.resume = ^{
        away();
        [game.rootViewController becomeFirstResponder];     // a keyboard plays the game again
        daisy_hold(0);
        if (daisy_mac) daisy_mac->hold(0);
    };
    window = [[UIWindow alloc] initWithWindowScene:over.windowScene];
    window.windowLevel = UIWindowLevelNormal + 1;
    window.rootViewController = [[UINavigationController alloc] initWithRootViewController:shelf];
    shelfHere = shelf;
    return shelf;
}
void daisy_library_pause(UIWindow *over) {
    if (window) return;
    daisy_hold(1);
    if (daisy_mac) daisy_mac->hold(1);
    [prefs() setObject:daisy_running() forKey:chosenKey];
    shelfOver(over);
    window.alpha = 0;
    [window makeKeyAndVisible];
    [UIView animateWithDuration:.2 animations:^{ window.alpha = 1; }];
    fprintf(stderr, "Transplant library: open over %s\n", daisy_running().UTF8String);
}
void daisy_library_ended(NSString *how) {
    daisy_library_over();
    howItEnded = [how hasSuffix:@"exited normally."] || [how containsString:@"(code 0"] ? nil : how;
    if (window) { window.hidden = YES; window = nil; }      // it ended behind the library
}
void daisy_library(UIWindow *over, dispatch_block_t chosen) {
    daisy_pad_start();
    daisy_library_begin();
    whenChosen = chosen;
    if (daisy_running()) [DaisySync.shared free:daisy_running()];      // it is over, and what it saved can go to the other devices
    const char *test = getenv("PE2_GAME");          // a test adds what is in Documents and chooses the game itself
    static BOOL tested;
    if (getenv("PE2_ADD") && !tested) for (NSURL *u in inDocuments(@[packageEnding])) { NSString *who = nil; NSError *e = nil; daisy_game_add(u, &who, &e); }
    if (getenv("PE2_ADD") && !tested) for (NSURL *u in inDocuments(@[engineEnding])) { NSError *e = nil; daisy_engine_take(u, nil, &e); }
    for (DaisyGame *g in test && !tested ? daisy_games(NO) : @[]) if ([g.ident isEqual:@(test)]) {
        tested = YES;
        NSError *e = nil;
        if (daisy_game_ready(g, ^BOOL(NSString *s, unsigned long long d, unsigned long long t) { (void)s; (void)d; (void)t; return YES; }, &e) && daisy_game_load(g, &e)) { chosen(); return; }
    }
    tested = YES;
    /* For pictures: welcome, steps, empty or firstgame, with made-up data. PE2_ONBOARD_DONE says how many of the three steps are done. */
    NSString *demo = getenv("PE2_ONBOARD") ? @(getenv("PE2_ONBOARD")) : nil;
    if ([demo isEqual:@"firstgame"]) [prefs() registerDefaults:@{samplesKey: @YES}];
    else if (demo) demoDone = getenv("PE2_ONBOARD_DONE") ? atoi(getenv("PE2_ONBOARD_DONE")) : [demo isEqual:@"steps"];
    DaisyShelf *shelf = shelfOver(over);
    shelf.next = [prefs() stringForKey:nextKey];            // the game that the player closed the last one for
    [prefs() removeObjectForKey:nextKey];
    shelf.said = howItEnded;
    howItEnded = nil;
    [window makeKeyAndVisible];
    if (demo) dispatch_async(dispatch_get_main_queue(), ^{
        if ([demo isEqual:@"welcome"] || [demo isEqual:@"steps"]) openGuide(shelf, [demo isEqual:@"steps"]);
        else if ([demo isEqual:@"firstgame"]) showFirstGame(shelf, shelf.games.firstObject, nil);
    });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        daisy_engine_check();
        dispatch_async(dispatch_get_main_queue(), ^{
            NSString *why = daisy_engine_failure();
            if (why && shelfHere == shelf && atRest())
                daisy_tell(shelf, @"The update did not start", [NSString stringWithFormat:@"%@. Transplant %@ runs in its place, and nothing of yours changed. Send the update again from your Mac.", why, daisy_engine_number()]);
            renewEngine();
        });
    });
    if (getenv("PE2_SIDESTORE")) askSideStore(shelf, nil);     // a test: the rows are only there in an app that is signed for a team
}
/* The app's own link: reopen's, which needs nothing, or SideStore's answer. */
void daisy_library_link(NSURL *url) {
    if (url.isFileURL) {
        BOOL playing = !window;
        if (playing && daisy_launch_home) daisy_launch_home();         // the game is held, and the library says what came
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, playing ? NSEC_PER_SEC / 2 : 0), dispatch_get_main_queue(), ^{
            UIViewController *over = window.rootViewController;
            while (over.presentedViewController && !over.presentedViewController.isBeingDismissed) over = over.presentedViewController;
            if (over) takeSaves(over, url); else fprintf(stderr, "Transplant saves: a file came while a game was starting, and was left out\n");
        });
        return;
    }
    if (![url.host isEqual:@"certificate"]) return;
    NSDate *asked = [prefs() objectForKey:askedKey];
    dispatch_block_t then = sideStoreThen;
    [prefs() removeObjectForKey:askedKey];
    sideStoreThen = nil;
    NSTimeInterval ago = [asked isKindOfClass:NSDate.class] ? -asked.timeIntervalSinceNow : -1;
    if (ago < 0 || ago > 600) { fprintf(stderr, "Transplant signing: a certificate that was not asked for was left out\n"); return; }
    UIViewController *over = window.rootViewController;
    if (!over) return;
    while (over.presentedViewController && !over.presentedViewController.isBeingDismissed) over = over.presentedViewController;
    // SideStore writes the password as it is, so it can have any character: it is all that follows its name
    NSString *q = url.query ?: @"", *password = @"";
    NSRange at = [q rangeOfString:@"&password="];
    if (at.length) { password = [q substringFromIndex:NSMaxRange(at)]; password = password.stringByRemovingPercentEncoding ?: password; q = [q substringToIndex:at.location]; }
    NSString *text = [q hasPrefix:@"data="] ? [q substringFromIndex:5].stringByRemovingPercentEncoding : nil;
    NSData *p12 = text.length ? [[NSData alloc] initWithBase64EncodedString:text options:0] : nil;
    if (!p12.length) { daisy_tell(over, @"SideStore sent no certificate", @"Sign in to SideStore first, then try again. You can also choose the certificate as a file that ends in .p12."); return; }
    during(over, @"Adding the certificate", ^NSError *{ NSError *e = nil; if (!daisy_sign_keep(p12, password, &e)) return e; daisy_engine_check(); return (NSError *)nil; }, ^(BOOL ok) {
        if (!ok) return;
        if (then) then();
        [shelfHere look];
        daisy_tell(over, @"Certificate added", @"Transplant signs your games with it. It stays on this device.");
    });
}
