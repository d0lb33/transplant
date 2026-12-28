/* The launcher of an app that is one game: the game's cover, its state in one sentence, and Play. The cover's own strongest color fills the screen.
 *
 * For an app built with --external-data it also gets the files. ios/game_import.m installs them, ios/GameSource.m remembers
 * the zip, and ios/zip_stream.m reads from it while the game runs. A zip in the app's Documents folder is offered by name
 * (Finder, Files or devicectl can put one there), which also works where the system picker does not.
 *
 * On a Mac the Transplant app opens the game and has its launch options and mods, so a game that is ready starts at once. It also
 * hands over the zip (given), so there is something to choose here only for a game that was opened from the Finder before it had
 * its files, or whose zip is out of reach.
 *
 * The app with many games does all of this in its library (ios/LibraryUI.m) and takes only the drawing helpers from here, and
 * what happens when a drive goes away while a game runs. */
#import "Launcher.h"
#import "LaunchOptions.h"
#import "GameSource.h"
#import "game_import.h"
#import "zip_stream.h"
#import "PadMenu.h"
#import "Glass.h"
#ifdef DAISY_MODS
#import "Mods.h"
#import "ModsUI.h"
#endif
#ifdef DAISY_TOUCH_CONTROLLER
#import "TouchController.h"
#endif
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <stdatomic.h>

static NSURL *manifestURL(void) { return [NSBundle.mainBundle URLForResource:@"GameFiles" withExtension:@"plist"]; }
BOOL daisy_external_data(void) {
    return manifestURL() && ![NSBundle.mainBundle URLForResource:@"data" withExtension:nil];
}
#ifndef DAISY_LIBRARY_HOST
static NSString *const streamKey = @"DaisyPlayFromZip";
static NSString *sizeText(unsigned long long n) {
    return [NSByteCountFormatter stringFromByteCount:(long long)n countStyle:NSByteCountFormatterCountStyleFile];
}
static NSString *thisDevice(void) {
#if TARGET_OS_MACCATALYST
    return @"this Mac";
#else
    return [@"this " stringByAppendingString:UIDevice.currentDevice.model];
#endif
}

// ---------------------------------------------------------------- what it looks like

static UIImage *cover(BOOL *isIcon) {
    *isIcon = NO;
    for (NSString *kind in @[@"jpg", @"png", @"heic"]) {
        NSString *path = [NSBundle.mainBundle pathForResource:@"LauncherArt" ofType:kind];
        UIImage *art = path ? [UIImage imageWithContentsOfFile:path] : nil;
        if (art) return art;
    }
    *isIcon = YES;
    NSDictionary *icon = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleIcons"][@"CFBundlePrimaryIcon"];
    return [UIImage imageNamed:[icon[@"CFBundleIconFiles"] lastObject] ?: @"AppIcon"] ?: [UIImage imageNamed:@"AppIcon"];
}

#endif

/* The hue most of the picture's vivid parts share, or Transplant's green for a grey picture. */
static UIColor *fieldFor(UIImage *image) {
    UIColor *own = [UIColor colorWithRed:.07 green:.36 blue:.29 alpha:1];
    if (!image.CGImage) return own;
    enum { N = 48, BINS = 24 };
    uint8_t px[N * N * 4] = {0};
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(px, N, N, 8, N * 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!c) return own;
    CGContextDrawImage(c, CGRectMake(0, 0, N, N), image.CGImage);
    CGContextRelease(c);
    double weight[BINS] = {0}, sum[BINS][3] = {{0}};
    for (int i = 0; i < N * N; i++) {
        CGFloat h, s, v, a;
        [[UIColor colorWithRed:px[4 * i] / 255. green:px[4 * i + 1] / 255. blue:px[4 * i + 2] / 255. alpha:1] getHue:&h saturation:&s brightness:&v alpha:&a];
        double w = s * s * v * px[4 * i + 3] / 255.;
        int b = MIN((int)(h * BINS), BINS - 1);
        weight[b] += w;
        for (int k = 0; k < 3; k++) sum[b][k] += w * px[4 * i + k] / 255.;
    }
    int best = 0;
    for (int b = 1; b < BINS; b++) if (weight[b] > weight[best]) best = b;
    if (weight[best] < N * N * .02) return own;
    CGFloat h, s, v, a;
    [[UIColor colorWithRed:sum[best][0] / weight[best] green:sum[best][1] / weight[best] blue:sum[best][2] / weight[best] alpha:1] getHue:&h saturation:&s brightness:&v alpha:&a];
    return [UIColor colorWithHue:h saturation:MIN(MAX(s, .55), .92) brightness:MIN(MAX(v, .34), .97) alpha:1];
}
static CGFloat luminance(UIColor *c) {
    CGFloat p[4];
    [c getRed:&p[0] green:&p[1] blue:&p[2] alpha:&p[3]];
    for (int i = 0; i < 3; i++) p[i] = p[i] <= .03928 ? p[i] / 12.92 : pow((p[i] + .055) / 1.055, 2.4);
    return .2126 * p[0] + .7152 * p[1] + .0722 * p[2];
}
UIColor *daisy_darker(UIColor *c, CGFloat by) {
    CGFloat h, s, v, a;
    [c getHue:&h saturation:&s brightness:&v alpha:&a];
    return [UIColor colorWithHue:h saturation:s brightness:v * by alpha:1];
}

/* Four panes of a window, one of them grown into an app icon. */
UIImage *daisy_mark(CGFloat side, UIColor *ink) {
    return [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)] imageWithActions:^(UIGraphicsImageRendererContext *x) {
        (void)x;
        CGFloat p = side * .40, big = side * .53;
        [ink setFill];
        [[UIBezierPath bezierPathWithRect:CGRectMake(0, 0, p, p)] fill];
        [[UIBezierPath bezierPathWithRect:CGRectMake(0, side - p, p, p)] fill];
        [[UIBezierPath bezierPathWithRect:CGRectMake(side - p, side - p, p, p)] fill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(side - big, 0, big, big) cornerRadius:big * .27] fill];
    }];
}

UIColor *daisy_field(UIImage *cover, UIColor **ink) {
    UIColor *field = fieldFor(cover);
    BOOL light = luminance(field) > .36;                  // yellow and the like take black text
    while (!light && luminance(field) > .13) field = daisy_darker(field, .95);   // white text, small print included, stays readable
    *ink = light ? UIColor.blackColor : UIColor.whiteColor;
    return field;
}

#ifndef DAISY_LIBRARY_HOST
@interface DaisyLauncher : UIViewController <UIDocumentPickerDelegate, DaisyPadMenu>
@property(nonatomic, strong) DaisyGameFiles *files;       // nil when the app carries the game
@property(nonatomic, strong) DaisyGameSource *source;
@property(nonatomic, strong) NSURL *root, *given;            // given: the zip or folder from the Transplant app, until it is used
@property(nonatomic, copy) dispatch_block_t play;
@property(nonatomic) UIInterfaceOrientationMask turns;
@end

typedef NS_ENUM(NSInteger, State) { Checking, Working, Empty, Ready, Away };

@implementation DaisyLauncher {
    UIImageView *_cover;
    UIView *_side;
    UIScrollView *_scroll;
    UIStackView *_column, *_buttons, *_zipRow;
    UILabel *_title, *_say, *_zipNote;
    UIProgressView *_bar;
    UIButton *_main, *_second, *_mods, *_change;
    UISwitch *_stream;
    DaisyPadHints *_hints;
    UIColor *_field, *_ink;
    NSArray<NSLayoutConstraint *> *_wide, *_tall;
    BOOL _isIcon, _pickingToStream, _asked, _handed;      // asked: for files, so the player is at this screen. handed: given was used
    State _state;
    NSUInteger _missing;
    NSError *_error, *_failure;                           // what the sentence says; why the last change did not happen
    NSURL *_found;
    NSTimer *_poll;
    atomic_bool _stop;
}

- (UILabel *)label:(UIFont *)font alpha:(CGFloat)alpha {
    UILabel *l = [UILabel new];
    l.font = font;
    l.textColor = [_ink colorWithAlphaComponent:alpha];
    l.numberOfLines = 0;
    l.adjustsFontForContentSizeCategory = YES;
    [l setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];   // wrap, never push the cover
    return l;
}
- (UIButton *)button:(NSString *)title icon:(NSString *)icon solid:(BOOL)solid action:(SEL)action {
    UIButtonConfiguration *c = solid ? daisy_glass_main(_ink, _field) : daisy_glass_button(_ink);
    c.title = title;
    c.image = icon ? [UIImage systemImageNamed:icon withConfiguration:[UIImageSymbolConfiguration configurationWithScale:UIImageSymbolScaleMedium]] : nil;
    c.imagePadding = 8;
    c.titleLineBreakMode = NSLineBreakByTruncatingMiddle;
    if (solid) {
        c.contentInsets = NSDirectionalEdgeInsetsMake(13, 30, 13, 34);
        c.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *a) {
            NSMutableDictionary *m = [a mutableCopy];
            m[NSFontAttributeName] = [UIFont systemFontOfSize:20 weight:UIFontWeightBold];
            return m;
        };
    } else {
        c.contentInsets = NSDirectionalEdgeInsetsMake(13, 20, 13, 20);
    }
    UIButton *b = [UIButton buttonWithConfiguration:c primaryAction:nil];
    b.preferredBehavioralStyle = UIBehavioralStylePad;    // the Mac would draw its own small grey button
    if (action) [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [b setContentHuggingPriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
    return b;
}
static void retitle(UIButton *b, NSString *title, NSString *icon) {
    UIButtonConfiguration *c = b.configuration;
    c.title = title;
    c.image = icon ? [UIImage systemImageNamed:icon] : nil;
    b.configuration = c;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    UIImage *art = cover(&_isIcon);
    UIColor *ink = nil;
    _field = daisy_field(art, &ink);
    _ink = ink;
    BOOL light = [_ink isEqual:UIColor.blackColor];
    self.overrideUserInterfaceStyle = light ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
    self.view.backgroundColor = _field;
    self.view.tintColor = _ink;

    _side = [UIView new];
    _side.backgroundColor = daisy_darker(_field, .82);
    _side.clipsToBounds = YES;
    _cover = [[UIImageView alloc] initWithImage:art ?: daisy_mark(180, _ink)];
    _cover.contentMode = _isIcon ? UIViewContentModeScaleAspectFit : UIViewContentModeScaleAspectFill;
    _cover.layer.cornerRadius = _isIcon && art ? 34 : 0;
    _cover.layer.cornerCurve = kCACornerCurveContinuous;
    _cover.clipsToBounds = YES;
    [_side addSubview:_cover];

    UIImageView *logo = [[UIImageView alloc] initWithImage:daisy_mark(17, _ink)];
    [logo setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UILabel *brand = [self label:[UIFont systemFontOfSize:16 weight:UIFontWeightSemibold] alpha:1];
    brand.text = @"Transplant";
    UIButtonConfiguration *round = daisy_glass_button(_ink);
    round.image = [UIImage systemImageNamed:@"gearshape" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightMedium]];
    round.contentInsets = NSDirectionalEdgeInsetsZero;
    UIButton *gear = [UIButton buttonWithConfiguration:round primaryAction:nil];
    gear.preferredBehavioralStyle = UIBehavioralStylePad;
    [gear addTarget:self action:@selector(settings) forControlEvents:UIControlEventTouchUpInside];
    gear.accessibilityLabel = @"Settings";
    [gear.widthAnchor constraintEqualToConstant:44].active = YES;
    [gear.heightAnchor constraintEqualToConstant:44].active = YES;
    gear.hidden = TARGET_OS_MACCATALYST;                  // Command and comma opens the settings in the game
    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[logo, brand, gear]];
    top.spacing = 8;
    top.alignment = UIStackViewAlignmentCenter;

    _title = [self label:[UIFont systemFontOfSize:46 weight:UIFontWeightBlack width:UIFontWidthExpanded] alpha:1];
    _title.text = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?: @"Game";
    _title.numberOfLines = 2;
    _title.adjustsFontSizeToFitWidth = YES;
    _title.minimumScaleFactor = .5;
    _title.accessibilityTraits = UIAccessibilityTraitHeader;
    _say = [self label:[UIFont preferredFontForTextStyle:UIFontTextStyleBody] alpha:.8];
    _bar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _bar.progressTintColor = _ink;
    _bar.trackTintColor = [_ink colorWithAlphaComponent:.2];

    _main = [self button:@"Play" icon:@"play.fill" solid:YES action:@selector(mainPressed)];
    _second = [self button:@"Cancel" icon:nil solid:NO action:@selector(secondPressed)];
    _mods = [self button:@"Mods" icon:@"shippingbox" solid:NO action:@selector(manageMods)];
    _buttons = [[UIStackView alloc] initWithArrangedSubviews:@[_main, _second, _mods, [UIView new]]];
    _buttons.spacing = 10;

    UILabel *zipTitle = [self label:[UIFont preferredFontForTextStyle:UIFontTextStyleHeadline] alpha:1];
    zipTitle.text = @"Play from the zip";
    _zipNote = [self label:[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote] alpha:.8];
    _change = [UIButton buttonWithType:UIButtonTypeSystem];
    _change.preferredBehavioralStyle = UIBehavioralStylePad;
    _change.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _change.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    [_change setAttributedTitle:[[NSAttributedString alloc] initWithString:@"Use another zip" attributes:@{NSUnderlineStyleAttributeName: @1, NSForegroundColorAttributeName: _ink,
        NSFontAttributeName: [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote]}] forState:UIControlStateNormal];
    [_change addTarget:self action:@selector(changeZip) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *words = [[UIStackView alloc] initWithArrangedSubviews:@[zipTitle, _zipNote, _change]];
    words.axis = UILayoutConstraintAxisVertical;
    words.spacing = 2;
    _stream = [UISwitch new];
    _stream.preferredStyle = UISwitchStyleSliding;
    _stream.on = [daisy_game_defaults() boolForKey:streamKey];
    _stream.onTintColor = light ? UIColor.blackColor : daisy_darker(_field, .45);
    _stream.accessibilityLabel = zipTitle.text;
    [_stream addTarget:self action:@selector(streamChanged) forControlEvents:UIControlEventValueChanged];
    [_stream setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_stream setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    _zipRow = [[UIStackView alloc] initWithArrangedSubviews:@[words, _stream]];
    _zipRow.spacing = 20;
    _zipRow.alignment = UIStackViewAlignmentTop;

    _hints = [DaisyPadHints new];
    _hints.ink = _ink;
    _hints.alignment = UIStackViewAlignmentCenter;
    _hints.distribution = UIStackViewDistributionEqualSpacing;

    UIView *gapAbove = [UIView new], *gapBelow = [UIView new];
    _column = [[UIStackView alloc] initWithArrangedSubviews:@[top, gapAbove, _title, _say, _bar, _buttons, gapBelow, _zipRow, _hints]];
    _column.axis = UILayoutConstraintAxisVertical;
    [_column setCustomSpacing:6 afterView:_title];
    [_column setCustomSpacing:18 afterView:_say];
    [_column setCustomSpacing:18 afterView:_bar];
    [_column setCustomSpacing:14 afterView:_zipRow];
    _column.alignment = UIStackViewAlignmentFill;
    _scroll = [UIScrollView new];                         // large text on a phone held sideways
    _scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [_scroll addSubview:_column];
    [self.view addSubview:_side];
    [self.view addSubview:_scroll];
    for (UIView *v in @[_side, _cover, _scroll, _column]) v.translatesAutoresizingMaskIntoConstraints = NO;

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide, *in = _scroll.contentLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_column.topAnchor constraintEqualToAnchor:in.topAnchor], [_column.bottomAnchor constraintEqualToAnchor:in.bottomAnchor],
        [_column.leadingAnchor constraintEqualToAnchor:in.leadingAnchor], [_column.trailingAnchor constraintEqualToAnchor:in.trailingAnchor],
        [_column.widthAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.widthAnchor],
        [_column.heightAnchor constraintGreaterThanOrEqualToAnchor:_scroll.frameLayoutGuide.heightAnchor],
        [gapAbove.heightAnchor constraintGreaterThanOrEqualToConstant:8], [gapBelow.heightAnchor constraintGreaterThanOrEqualToConstant:18],
        [gapBelow.heightAnchor constraintEqualToAnchor:gapAbove.heightAnchor constant:10],
        [_side.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor], [_side.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-14],
    ]];
    if (_isIcon) [NSLayoutConstraint activateConstraints:@[
        [_cover.centerXAnchor constraintEqualToAnchor:_side.centerXAnchor], [_cover.centerYAnchor constraintEqualToAnchor:_side.centerYAnchor],
        [_cover.widthAnchor constraintEqualToConstant:150], [_cover.heightAnchor constraintEqualToConstant:150]]];
    else [NSLayoutConstraint activateConstraints:@[
        [_cover.topAnchor constraintEqualToAnchor:_side.topAnchor], [_cover.bottomAnchor constraintEqualToAnchor:_side.bottomAnchor],
        [_cover.leadingAnchor constraintEqualToAnchor:_side.leadingAnchor], [_cover.trailingAnchor constraintEqualToAnchor:_side.trailingAnchor]]];
    CGFloat shape = art && !_isIcon ? MIN(MAX(art.size.width / art.size.height, .6), 1) : .8;
    NSLayoutConstraint *natural = [_side.widthAnchor constraintEqualToAnchor:self.view.heightAnchor multiplier:shape];
    natural.priority = UILayoutPriorityRequired - 1;
    _wide = @[natural, [_side.widthAnchor constraintLessThanOrEqualToAnchor:self.view.widthAnchor multiplier:.46],
        [_side.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_scroll.leadingAnchor constraintEqualToAnchor:_side.trailingAnchor constant:30],
        [_scroll.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-20],
        [_scroll.widthAnchor constraintLessThanOrEqualToConstant:620], [_scroll.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8]];
    NSLayoutConstraint *fill = [_scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20];
    fill.priority = UILayoutPriorityRequired - 1;
    _wide = [_wide arrayByAddingObject:fill];
    _tall = @[[_side.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_side.heightAnchor constraintEqualToAnchor:self.view.heightAnchor multiplier:.40],
        [_scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:24], [_scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-24],
        [_scroll.topAnchor constraintEqualToAnchor:_side.bottomAnchor constant:10]];

    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(cameBack) name:UIApplicationDidBecomeActiveNotification object:nil];
    [self check];
}

- (void)viewWillLayoutSubviews {
    [super viewWillLayoutSubviews];
    BOOL wide = self.view.bounds.size.width > self.view.bounds.size.height;
    [NSLayoutConstraint deactivateConstraints:wide ? _tall : _wide];
    [NSLayoutConstraint activateConstraints:wide ? _wide : _tall];
    CGFloat size = MIN(MAX(self.view.bounds.size.width * (wide ? .052 : .115), 40), 76);
    if (fabs(_title.font.pointSize - size) > 1) _title.font = [UIFont systemFontOfSize:size weight:UIFontWeightBlack width:UIFontWidthExpanded];
}
- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return _turns; }
- (BOOL)canBecomeFirstResponder { return YES; }
- (void)viewDidAppear:(BOOL)animated { [super viewDidAppear:animated]; [self becomeFirstResponder]; }
- (NSArray<UIKeyCommand *> *)keyCommands { return daisy_pad_keys(); }
- (void)padPress:(DaisyPress)press {
    BOOL can = !_main.hidden && _main.enabled;
    if (press == PressA && can) [self mainPressed];
    else if (press == PressX && !_second.hidden) [self secondPressed];
    else if (press == PressY && !_mods.hidden) [self manageMods];
    else if (press == PressMenu && !TARGET_OS_MACCATALYST) [self settings];
    else if (press == PressB && _state == Working) [self secondPressed];
}

// ---------------------------------------------------------------- what it says

- (void)show:(State)state {
    _state = state;
    BOOL busy = state == Checking || state == Working, slim = _files != nil, streamed = slim && state != Empty && _files.streaming;
    [_poll invalidate];
    _poll = nil;
    UIApplication.sharedApplication.idleTimerDisabled = state == Working;
    _bar.hidden = state != Working;
    _main.hidden = busy;
    _main.enabled = state != Away;
    _second.hidden = state == Checking || state == Ready;
    _mods.hidden = YES;
    _zipRow.hidden = !slim || busy;
    _change.hidden = !streamed;
    _stream.on = [daisy_game_defaults() boolForKey:streamKey];

    NSString *zip = _source.name, *place = _source.place ?: thisDevice();
    if (state == Checking) _say.text = @"Checking the game files";
    if (state == Working) { retitle(_second, @"Cancel", nil); _bar.progress = 0; }
    if (state == Ready) {
        retitle(_main, @"Play", @"play.fill");
        if (TARGET_OS_MACCATALYST && !_asked) {
            dispatch_async(dispatch_get_main_queue(), ^{ [self start]; });
        }
        _say.text = !slim ? @"Ready to play." : streamed ? [NSString stringWithFormat:@"Ready to play from %@.", _source.place ?: @"the zip"] : @"Ready to play.";
        _zipNote.text = streamed ? [NSString stringWithFormat:@"%@ on %@. %@ stays inside it, so keep it there.", zip, place, sizeText(_files.streamedBytes)]
                                 : [NSString stringWithFormat:@"Off. The game is installed on %@ and uses %@.", thisDevice(), sizeText(_files.totalBytes)];
#if defined(DAISY_MODS) && !TARGET_OS_MACCATALYST
        NSError *e = nil;
        DaisyMods *mods = [[DaisyMods alloc] initWithRoot:_root];
        NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
        NSUInteger on = mods.order.count, waiting = [mods pendingArchivesInDocuments:docs error:&e].count;
        if (e) fprintf(stderr, "DAISY Mods: folder scan failed: %s\n", e.localizedDescription.UTF8String);
        _mods.hidden = NO;
        retitle(_mods, waiting ? [NSString stringWithFormat:@"Mods (%lu new)", (unsigned long)waiting] : on ? [NSString stringWithFormat:@"Mods (%lu on)", (unsigned long)on] : @"Mods", @"shippingbox");
        /* A replacement that crashes the game at its start must not lock the player out. */
        _second.hidden = !on || daisy_mod_root();
        retitle(_second, @"Play without mods", nil);
#endif
    }
    if (state == Away) {
        retitle(_main, @"Play", @"play.fill");
        _say.text = _error ? _error.localizedDescription :
            _source.place ? [NSString stringWithFormat:@"Connect %@ to play. The game is in %@ on that drive.", place, zip] :
            [NSString stringWithFormat:@"%@ is no longer where it was. Put it back, or choose where it is now.", zip ?: @"The game zip"];
        _zipNote.text = @"The large game files are in the zip, so the game needs it.";
        retitle(_second, @"Choose zip", nil);
        _change.hidden = YES;
        _poll = [NSTimer scheduledTimerWithTimeInterval:1.5 target:self selector:@selector(lookForDrive) userInfo:nil repeats:YES];
    }
    if (state == Empty) {
        _asked = YES;
        [self findZip];
        retitle(_main, _found ? [NSString stringWithFormat:@"Use %@", _found.lastPathComponent] : @"Choose zip", nil);
        retitle(_second, _found ? @"Choose another" : @"Choose folder", nil);
        _say.text = _error ? _error.localizedDescription : _missing && _missing < _files.fileCount ?
            [NSString stringWithFormat:@"%lu of %lu game files are missing or changed in this version. Choose the zip that has them.", (unsigned long)_missing, (unsigned long)_files.fileCount] :
            TARGET_OS_MACCATALYST ? @"Open this game from Transplant, which gives it its files. Or choose its zip here." :
            @"Add your game files to start. Choose the zip you made for this app, from this device or a drive.";
        _zipNote.text = _stream.on ? @"The zip stays where it is and the game reads from it. No second copy." :
            [NSString stringWithFormat:@"Off. The game is unpacked to %@ and uses %@. You can delete the zip afterwards.", thisDevice(), sizeText(_files.totalBytes)];
    }
    NSMutableArray *hints = [NSMutableArray array];
    if (!_main.hidden && _main.enabled) [hints addObject:@[@(PressA), _main.configuration.title]];
    if (!_second.hidden) [hints addObject:@[@(PressX), _second.configuration.title]];
    if (!_mods.hidden) [hints addObject:@[@(PressY), @"Mods"]];
    _hints.hints = hints;
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, state == Working ? _bar : _say);
}

/* The newest zip in Documents. */
- (void)findZip {
    _found = nil;
    NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSDate *newest = nil;
    for (NSURL *u in [NSFileManager.defaultManager contentsOfDirectoryAtURL:docs includingPropertiesForKeys:@[NSURLContentModificationDateKey]
                                                                    options:NSDirectoryEnumerationSkipsHiddenFiles error:nil]) {
        if ([u.pathExtension caseInsensitiveCompare:@"zip"] != NSOrderedSame) continue;
        NSDate *when = nil;
        [u getResourceValue:&when forKey:NSURLContentModificationDateKey error:nil];
        if (!newest || [when compare:newest] == NSOrderedDescending) { newest = when ?: NSDate.distantPast; _found = u; }
    }
}
- (void)cameBack { if (_state == Empty && !self.presentedViewController) [self show:Empty]; else if (_state == Away) [self lookForDrive]; }

// ---------------------------------------------------------------- what it does

- (DaisyProgress)progress {
    __block CFAbsoluteTime last = 0;
    atomic_store(&_stop, false);
    return ^BOOL(NSString *step, unsigned long long done, unsigned long long total) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now - last > .1) {
            last = now;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self->_state == Checking) { [self show:Working]; self->_second.hidden = YES; }
                if (self->_state != Working) return;
                self->_bar.progress = total ? (float)((double)done / (double)total) : 0;
                self->_say.text = [NSString stringWithFormat:@"%@\n%@ of %@", step, sizeText(done), sizeText(total)];
            });
        }
        return !atomic_load(&self->_stop);
    };
}

/* Where things stand: files installed, zip in reach. */
- (void)check {
    if (!_files) { [self show:Ready]; return; }
    [self show:Checking];
    DaisyProgress progress = [self progress];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        BOOL placeholders = [self.files usesZip], away = NO;
        self.files.streaming = placeholders;
        if (placeholders) {
            NSURL *zip = [self.source open];
            NSError *mount = nil;
            away = !zip || ![self.files mount:zip error:&mount];
            if (away && self.given && [self.files mount:self.given error:nil] && [self.source remember:self.given error:nil]) { away = NO; mount = nil; zip = self.given; }    // it moved
            if (zip && mount) error = mount;
        }
        NSArray *missing = away ? nil : [self.files missing:progress error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            State now = away ? Away : missing && !missing.count ? Ready : Empty;
            NSURL *given = self.given;
            self.given = nil;
            if (given && now != Ready) {
                self->_handed = YES;
                self->_state = Checking;
                [self importFrom:given streaming:placeholders || [daisy_game_defaults() boolForKey:streamKey]];
                return;
            }
            NSError *failure = self->_failure;
            self->_failure = nil;
            self->_error = error ?: now == Empty ? failure : nil;
            self->_missing = missing.count;
            if (placeholders) [daisy_game_defaults() setBool:YES forKey:streamKey];
            else if (missing && !missing.count) [daisy_game_defaults() setBool:NO forKey:streamKey];
            [self show:now];
            if (failure && now != Empty) [self tell:@"Nothing changed" message:failure.localizedDescription];
        });
    });
}
- (void)lookForDrive {
    if (_state != Away || self.presentedViewController) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if ([self.source open]) dispatch_async(dispatch_get_main_queue(), ^{ if (self->_state == Away && !self->_error) [self check]; });
    });
}

- (void)importFrom:(NSURL *)url streaming:(BOOL)streaming {
    if (_state == Working) return;
    [self show:Working];
    _say.text = [NSString stringWithFormat:@"Opening %@", url.lastPathComponent];
    DaisyProgress progress = [self progress];
    BOOL found = [url isEqual:_found];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL scoped = [url startAccessingSecurityScopedResource];
        BOOL isFolder = NO;
        [NSFileManager.defaultManager fileExistsAtPath:url.path isDirectory:&isFolder];
        BOOL stream = streaming && !isFolder;
        self.files.streaming = stream;
        __block BOOL ok = NO;
        __block NSError *failure = nil;
        NSError *coordination = nil;
        /* Coordination also downloads a file that is still in iCloud. */
        [[NSFileCoordinator new] coordinateReadingItemAtURL:url options:NSFileCoordinatorReadingWithoutChanges
                                                      error:&coordination byAccessor:^(NSURL *readable) {
            NSError *e = nil;
            ok = [self.files importFrom:readable progress:progress error:&e];
            if (ok && stream && [self.files usesZip]) ok = [self.source remember:url error:&e];
            failure = e;
        }];
        if (ok && !stream) { [self.files unmount]; [self.source forget]; }
        if (scoped) [url stopAccessingSecurityScopedResource];
        NSError *error = failure ?: coordination;
        NSLog(@"[DAISY iOS] game import%@: %@", stream ? @", played from the zip" : @"", ok ? @"complete" : error.localizedDescription);
        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL compressed = ok && stream && ![self.files usesZip];
            if (ok) [daisy_game_defaults() setBool:stream && !compressed forKey:streamKey];
            self->_failure = ok || error.code == NSUserCancelledError ? nil : error;
            [self check];                                 // after a failure too: an installed game still plays
            if (compressed && !self->_handed) [self tell:@"Installed instead" message:@"This zip compresses its large files, so they were unpacked. A zip made with tools/game_data.py can be played directly."];
            else if (found && !stream) [self offerToDelete:url];
        });
    });
}
- (void)tell:(NSString *)title message:(NSString *)message { daisy_tell(self, title, message); }
- (void)offerToDelete:(NSURL *)url {
    NSNumber *size = nil;
    [url getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
    daisy_ask(self, @"Game installed", [NSString stringWithFormat:@"Delete %@ from %@ to free %@? The installed game does not need it.",
        url.lastPathComponent, thisDevice(), sizeText(size.unsignedLongLongValue)], @[
        [DaisyAnswer named:@"Keep" kind:AnswerCancel does:nil],
        [DaisyAnswer named:@"Delete zip" kind:AnswerRemoves does:^{
            NSError *e = nil;
            if (![NSFileManager.defaultManager removeItemAtURL:url error:&e]) NSLog(@"[DAISY iOS] could not delete the zip: %@", e);
        }]]);
}

- (void)streamChanged {
    BOOL on = _stream.on;
    if (_state == Empty) { [daisy_game_defaults() setBool:on forKey:streamKey]; [self show:Empty]; return; }
    _stream.on = !on;                                     // the switch moves once the files have
    [self findZip];
    NSURL *zip = on ? _found : [_source open];
    if (!on && !zip) { [self tell:@"The zip is not connected" message:@"Connect its drive first. The large game files are copied from it."]; return; }
    NSString *message = on ? [NSString stringWithFormat:@"The installed copy of the large files is removed from %@, and the game reads them from the zip instead. Your saves stay.", thisDevice()]
        : [NSString stringWithFormat:@"The large files are copied out of the zip, which takes %@ on %@. The game then no longer needs the zip.", sizeText(_files.streamedBytes), thisDevice()];
    NSMutableArray *answers = [NSMutableArray array];
    if (zip) [answers addObject:[DaisyAnswer named:on ? [NSString stringWithFormat:@"Use %@", zip.lastPathComponent] : @"Install" kind:AnswerPlain does:^{ [self importFrom:zip streaming:on]; }]];
    if (on) [answers addObject:[DaisyAnswer named:@"Choose zip" kind:AnswerPlain does:^{ [self pick:UTTypeZIP streaming:YES]; }]];
    [answers addObject:[DaisyAnswer named:@"Cancel" kind:AnswerCancel does:nil]];
    daisy_ask(self, on ? @"Play from the zip?" : @"Install the game?", message, answers);
}

- (void)pick:(UTType *)type streaming:(BOOL)streaming {
    _pickingToStream = streaming;
    UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[type] asCopy:NO];
    p.delegate = self;
    [self presentViewController:p animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)picker;
    if (urls.firstObject) [self importFrom:urls.firstObject streaming:_pickingToStream];
}
- (void)changeZip { [self pick:UTTypeZIP streaming:YES]; }
- (void)mainPressed {
    if (_state == Ready) [self start];
    else if (_state == Empty && _found) [self importFrom:_found streaming:_stream.on];
    else if (_state == Empty) [self pick:UTTypeZIP streaming:_stream.on];
}
- (void)secondPressed {
    if (_state == Working) { atomic_store(&_stop, true); return; }
    if (_state == Away) { [self pick:UTTypeZIP streaming:YES]; return; }
#ifdef DAISY_MODS
    if (_state == Ready) { daisy_mod_skip_once(); [self start]; return; }
#endif
    if (!_found) { [self pick:UTTypeFolder streaming:NO]; return; }
    daisy_ask(self, @"Where are the game files?", nil, @[
        [DaisyAnswer named:@"Choose zip" kind:AnswerPlain does:^{ [self pick:UTTypeZIP streaming:self->_stream.on]; }],
        [DaisyAnswer named:@"Choose folder" kind:AnswerPlain does:^{ [self pick:UTTypeFolder streaming:NO]; }],
        [DaisyAnswer named:@"Cancel" kind:AnswerCancel does:nil]]);
}
- (void)settings {
#ifdef DAISY_TOUCH_CONTROLLER
    daisy_touch_settings(self);
#endif
}
- (void)manageMods {
#ifdef DAISY_MODS
    UIViewController *list = daisy_mod_controller(_root);
    __weak typeof(self) weak = self;
    list.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithPrimaryAction:[UIAction actionWithTitle:@"Done" image:nil identifier:nil handler:^(UIAction *x) {
        (void)x;
        [weak dismissViewControllerAnimated:YES completion:^{ [weak show:Ready]; }];
    }]];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:list];
    nav.modalInPresentation = YES;
    [self presentViewController:nav animated:YES completion:nil];
#endif
}
- (void)start {
    dispatch_block_t play = _play;
    if (!play) return;
    [_poll invalidate];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    UIApplication.sharedApplication.idleTimerDisabled = NO;
    _play = nil;
    play();
}
@end
#endif

// ---------------------------------------------------------------- the drive goes away while the game runs

@interface DaisyDriveAway : UIViewController <UIDocumentPickerDelegate>
@property(nonatomic, strong) DaisyGameSource *source;
@end
@implementation DaisyDriveAway
- (void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = [UIColor colorWithWhite:0 alpha:.78];
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"externaldrive.badge.xmark" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:44]]];
    icon.tintColor = UIColor.whiteColor;
    icon.contentMode = UIViewContentModeCenter;
    UILabel *head = [UILabel new], *say = [UILabel new];
    head.font = [UIFont systemFontOfSize:26 weight:UIFontWeightBold];
    head.text = _source.place ? [NSString stringWithFormat:@"Reconnect %@", _source.place] : @"The game zip is missing";
    say.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    say.text = [NSString stringWithFormat:@"The game needs %@ to load more. It goes on by itself once the zip is back.", _source.name];
    UIButton *choose = [UIButton buttonWithConfiguration:UIButtonConfiguration.grayButtonConfiguration primaryAction:nil];
    [choose setTitle:@"Choose zip" forState:UIControlStateNormal];
    [choose addTarget:self action:@selector(choose) forControlEvents:UIControlEventTouchUpInside];
    for (UILabel *l in @[head, say]) { l.textColor = UIColor.whiteColor; l.numberOfLines = 0; l.textAlignment = NSTextAlignmentCenter; }
    UIStackView *s = [[UIStackView alloc] initWithArrangedSubviews:@[icon, head, say, choose]];
    s.axis = UILayoutConstraintAxisVertical;
    s.alignment = UIStackViewAlignmentCenter;
    s.spacing = 12;
    s.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:s];
    [NSLayoutConstraint activateConstraints:@[[s.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor], [s.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [s.widthAnchor constraintLessThanOrEqualToConstant:420], [s.widthAnchor constraintLessThanOrEqualToAnchor:self.view.widthAnchor constant:-48]]];
}
- (BOOL)prefersStatusBarHidden { return YES; }
- (void)choose {
    UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeZIP] asCopy:NO];
    p.delegate = self;
    [self presentViewController:p animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)picker;
    BOOL scoped = [urls.firstObject startAccessingSecurityScopedResource];
    if (urls.firstObject) [_source remember:urls.firstObject error:nil];      // the waiting thread tries it next
    if (scoped) [urls.firstObject stopAccessingSecurityScopedResource];
}
@end

static DaisyGameFiles *playing;
static DaisyGameSource *playingFrom;
static __weak UIWindowScene *playingIn;
static UIWindow *overWindow(UIWindowScene *scene, UIWindowLevel level, UIViewController *root) {
    UIWindow *w = [[UIWindow alloc] initWithWindowScene:scene];
    w.windowLevel = level;
    w.rootViewController = root;
    [w makeKeyAndVisible];
    return w;
}
/* On the thread that wanted to read. Only that thread waits, so a game that loads in the background may keep moving. */
static BOOL driveAway(void) {
    if (!playing) return NO;
    fprintf(stderr, "DAISY Zip: %s cannot be read, waiting for it\n", playingFrom.name.UTF8String);
    __block UIWindow *notice = nil, *before = nil;
    BOOL main = NSThread.isMainThread;
    dispatch_block_t show = ^{
        UIWindowScene *scene = playingIn;
        if (!scene) return;
        before = scene.keyWindow;
        DaisyDriveAway *c = [DaisyDriveAway new];
        c.source = playingFrom;
        notice = overWindow(scene, UIWindowLevelAlert, c);
    };
    if (main) show(); else dispatch_async(dispatch_get_main_queue(), show);
    for (;;) {
        @autoreleasepool {
            NSURL *zip = [playingFrom open];
            if (zip && [playing reconnect:zip]) break;
        }
        if (main) CFRunLoopRunInMode(kCFRunLoopDefaultMode, .5, false); else usleep(500000);
    }
    fprintf(stderr, "DAISY Zip: %s is back\n", playingFrom.name.UTF8String);
    dispatch_async(dispatch_get_main_queue(), ^{ notice.hidden = YES; notice = nil; [before makeKeyWindow]; });
    return YES;
}

void (^daisy_launch_home)(void);
NSString *daisy_launch_name;
#ifdef DAISY_LIBRARY_HOST
void daisy_play_from(DaisyGameFiles *files, DaisyGameSource *source) { playing = files; playingFrom = source; }
BOOL daisy_plays_from_zip(void) { return playing.streamedBytes > 0; }
void daisy_launch(UIViewController *host, NSURL *root, dispatch_block_t start) {      // the library has seen to the files
    (void)root;
    playingIn = host.view.window.windowScene;
    daisy_zip_lost = driveAway;
    [host becomeFirstResponder];
    start();
}
#else
void daisy_launch(UIViewController *host, NSURL *root, dispatch_block_t start) {
    daisy_pad_start();
    [daisy_game_defaults() registerDefaults:@{streamKey: @YES}];
    [NSFileManager.defaultManager createDirectoryAtURL:root withIntermediateDirectories:YES attributes:nil error:nil];
    UIWindow *game = host.view.window;
#if TARGET_OS_MACCATALYST
    BOOL plain = daisy_from_transplant();
#ifdef DAISY_MODS
    if (plain) daisy_mod_skip_once();
#else
    (void)plain;
#endif
    if (!daisy_external_data()) {                            // the app has the game's files, so there is nothing to ask
        playingIn = game.windowScene;
        [host becomeFirstResponder];
        start();
        return;
    }
#endif
    DaisyLauncher *c = [DaisyLauncher new];
    c.root = root;
    c.turns = host.supportedInterfaceOrientations;
    if (daisy_external_data()) {
        c.files = [[DaisyGameFiles alloc] initWithManifest:manifestURL() root:root];
        c.source = [[DaisyGameSource alloc] initWithRoot:root];
        c.given = [DaisyGameSource given];
    }
    playing = c.files;
    playingFrom = c.source;
    playingIn = game.windowScene;
    daisy_zip_lost = driveAway;
    __block UIWindow *window = nil;
    c.play = ^{
        [game makeKeyWindow];
        [host becomeFirstResponder];                         // a keyboard now plays the game
        [UIView animateWithDuration:.25 animations:^{ window.alpha = 0; } completion:^(BOOL done) { (void)done; window.hidden = YES; window = nil; }];
        start();
    };
    window = overWindow(game.windowScene, UIWindowLevelNormal + 1, c);
    if (getenv("PE2_PLAY") && !daisy_external_data()) c.play();      // a test starts the game itself
}
#endif
