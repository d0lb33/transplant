#import "PadMenu.h"
#import "TouchController.h"
#import "Glass.h"
#import <GameController/GameController.h>
#import <objc/runtime.h>
#include <stdatomic.h>

// ---------------------------------------------------------------- what is pressed

static _Atomic int inMenu;
static double pressed;                                      // when a controller or a keyboard last chose something
int daisy_pad_menu(void) { return inMenu; }

#if TARGET_OS_SIMULATOR
/* A simulator has no controller. A test writes the pressed buttons to a file, as bits of DaisyPress. */
static GCExtendedGamepad *testPad(void) {
    static GCController *c;
    const char *path = getenv("PE2_PAD");
    if (!path) return nil;
    c = c ?: [GCController controllerWithExtendedGamepad];
    unsigned bits = (unsigned)strtoul([NSString stringWithContentsOfFile:@(path) encoding:NSUTF8StringEncoding error:nil].UTF8String ?: "0", NULL, 16);
    GCExtendedGamepad *g = c.extendedGamepad;
    [g.dpad setValueForXAxis:(bits >> PressRight & 1) - (float)(bits >> PressLeft & 1) yAxis:(bits >> PressUp & 1) - (float)(bits >> PressDown & 1)];
    struct { GCControllerButtonInput *b; DaisyPress p; } all[] = {{g.buttonA, PressA}, {g.buttonB, PressB}, {g.buttonX, PressX}, {g.buttonY, PressY},
        {g.leftShoulder, PressLB}, {g.rightShoulder, PressRB}, {g.buttonMenu, PressMenu}, {g.buttonOptions, PressView}};
    for (int i = 0; i < 8; i++) [all[i].b setValue:bits >> all[i].p & 1];
    return g;
}
#endif
static NSArray<GCExtendedGamepad *> *pads(void) {
    NSMutableArray *all = [NSMutableArray array];
    for (GCController *c in GCController.controllers) if (c.extendedGamepad) [all addObject:c.extendedGamepad];
#if TARGET_OS_SIMULATOR
    if (testPad()) [all addObject:testPad()];
#endif
    return all;
}
static unsigned bitsOf(GCExtendedGamepad *g) {
    float x = g.leftThumbstick.xAxis.value, y = g.leftThumbstick.yAxis.value;
    BOOL wide = fabsf(x) > fabsf(y);                          // a stick pushed at an angle means one way
    BOOL on[PressCount] = {
        [PressUp] = g.dpad.up.pressed || (!wide && y > .55f), [PressDown] = g.dpad.down.pressed || (!wide && y < -.55f),
        [PressLeft] = g.dpad.left.pressed || (wide && x < -.55f), [PressRight] = g.dpad.right.pressed || (wide && x > .55f),
        [PressA] = g.buttonA.pressed, [PressB] = g.buttonB.pressed, [PressX] = g.buttonX.pressed, [PressY] = g.buttonY.pressed,
        [PressLB] = g.leftShoulder.pressed, [PressRB] = g.rightShoulder.pressed, [PressMenu] = g.buttonMenu.pressed, [PressView] = g.buttonOptions.pressed};
    unsigned bits = 0;
    for (int i = 0; i < PressCount; i++) if (on[i]) bits |= 1u << i;
    return bits;
}
BOOL daisy_pad_here(void) { return pads().count > 0; }
NSString *daisy_pad_name(void) {
    GCExtendedGamepad *g = pads().firstObject;
    return g ? g.controller.vendorName ?: @"Game controller" : nil;
}
UIImage *daisy_pad_glyph(DaisyPress press) {
    GCExtendedGamepad *g = pads().firstObject;
    GCControllerElement *e = press == PressA ? g.buttonA : press == PressB ? g.buttonB : press == PressX ? g.buttonX : press == PressY ? g.buttonY :
        press == PressMenu ? g.buttonMenu : press == PressView ? g.buttonOptions : press == PressLB ? g.leftShoulder : press == PressRB ? g.rightShoulder : (GCControllerElement *)g.dpad;
    static NSString *const usual[PressCount] = {@"dpad.fill", @"dpad.fill", @"dpad.fill", @"dpad.fill", @"a.circle.fill", @"b.circle.fill", @"x.circle.fill", @"y.circle.fill",
        @"lb.button.roundedbottom.horizontal.fill", @"rb.button.roundedbottom.horizontal.fill", @"line.3.horizontal.circle.fill", @"rectangle.fill.on.rectangle.fill.circle.fill"};
    NSString *name = e.sfSymbolsName;
    UIImage *own = name ? [UIImage systemImageNamed:[name stringByAppendingString:@".fill"]] ?: [UIImage systemImageNamed:name] : nil;
    return own ?: [UIImage systemImageNamed:usual[press]] ?: [UIImage systemImageNamed:@"gamecontroller.fill"];
}

// ---------------------------------------------------------------- whose it is

/* The view controller in front, or nil when that is the game. iOS keeps windows of its own kind over the app's. */
static UIViewController *inFront(void) {
    UIWindow *top = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) if ([s isKindOfClass:UIWindowScene.class])
        for (UIWindow *w in ((UIWindowScene *)s).windows)
            if (w.class == UIWindow.class && !w.hidden && w.alpha > .5 && w.rootViewController && w.windowLevel <= UIWindowLevelAlert && (!top || w.windowLevel >= top.windowLevel)) top = w;
    UIViewController *c = top.rootViewController, *root = c;
    while (c.presentedViewController && !c.presentedViewController.isBeingDismissed) c = c.presentedViewController;
    if ([c isKindOfClass:UINavigationController.class]) c = ((UINavigationController *)c).topViewController;
    return c == root && ![c conformsToProtocol:@protocol(DaisyPadMenu)] ? nil : c;
}

/* The system's own alert, asked by daisy_ask: it cannot be a DaisyPadMenu itself, so it carries one. */
@interface DaisyAlertPad : NSObject <DaisyPadMenu>
@property(nonatomic, weak) UIAlertController *alert;
@property(nonatomic) NSArray<DaisyAnswer *> *answers;
@property(nonatomic) NSInteger at;
@end
static const char padKey;
static id<DaisyPadMenu> menuOf(UIViewController *c) {
    return [c conformsToProtocol:@protocol(DaisyPadMenu)] ? (id<DaisyPadMenu>)c : [c isKindOfClass:UIAlertController.class] ? objc_getAssociatedObject(c, &padKey) : nil;
}

@interface DaisyPadReader : NSObject
@end
@implementation DaisyPadReader {
    NSTimer *_timer;
    unsigned _was;
    DaisyPress _held;
    double _again, _both;
    BOOL _fast;
}
- (void)pace:(BOOL)fast {                                     // a menu answers at once; a game only has to be asked for the settings
    if (_timer && _fast == fast) return;
    [_timer invalidate];
    _fast = fast;
    _timer = [NSTimer timerWithTimeInterval:fast ? 1 / 60. : .1 target:self selector:@selector(tick) userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
}
- (void)tick {
    UIViewController *front = inFront();
    inMenu = front != nil;
    [self pace:front != nil];
    unsigned now = 0;
    for (GCExtendedGamepad *g in pads()) now |= bitsOf(g);
    unsigned fresh = now & ~_was;
    double time = CACurrentMediaTime();
    _was = now;
    unsigned both = 1u << PressMenu | 1u << PressView;
    if (!front) {
        if ((now & both) != both) _both = 0;
        else if (!_both) _both = time;
        else if (_both > 0 && time - _both > .35) { _both = -1; [NSNotificationCenter.defaultCenter postNotificationName:@"DaisyOpenSettings" object:nil]; }
        return;
    }
    id<DaisyPadMenu> menu = menuOf(front);
    if (!menu) return;                                        // the system's own, such as the file picker
    for (int i = 0; i < PressCount; i++) if (fresh >> i & 1) {
        if (i <= PressRight) { _held = i; _again = time + .38; }
        pressed = time;
        [menu padPress:i];
        return;                                               // one at a time: the first may have closed this menu
    }
    if (_held <= PressRight && now >> _held & 1 && time > _again) { _again = time + .11; [menu padPress:_held]; }
}
- (void)changed { [NSNotificationCenter.defaultCenter postNotificationName:@"DaisyPadsChanged" object:nil]; }
@end

void daisy_pad_start(void) {
    static DaisyPadReader *reader;
    if (reader) return;
    reader = [DaisyPadReader new];
    for (NSString *n in @[GCControllerDidConnectNotification, GCControllerDidDisconnectNotification])
        [NSNotificationCenter.defaultCenter addObserver:reader selector:@selector(changed) name:n object:nil];
    [reader pace:YES];
}

@implementation UIViewController (DaisyPadKeys)
- (void)daisyKey:(UIKeyCommand *)key {
    pressed = CACurrentMediaTime();
    UIViewController *front = inFront();                      // the screen under an alert can still have the keys
    [([front isKindOfClass:UIAlertController.class] ? menuOf(front) : menuOf(self)) padPress:[key.propertyList intValue]];
}
@end
NSArray<UIKeyCommand *> *daisy_pad_keys(void) {
    NSArray *keys = @[@[UIKeyInputUpArrow, @(PressUp)], @[UIKeyInputDownArrow, @(PressDown)], @[UIKeyInputLeftArrow, @(PressLeft)], @[UIKeyInputRightArrow, @(PressRight)],
                      @[@"\r", @(PressA)], @[UIKeyInputEscape, @(PressB)]];
    NSMutableArray *all = [NSMutableArray array];
    for (NSArray *k in keys) {
        UIKeyCommand *c = [UIKeyCommand commandWithTitle:@"" image:nil action:@selector(daisyKey:) input:k[0] modifierFlags:0 propertyList:k[1]];
        c.wantsPriorityOverSystemBehavior = YES;
        [all addObject:c];
    }
    return all;
}

/* Over a game, iOS does not always offer a sheet's key commands and passes the press up to the game instead. So a menu that has
 * the keys also reads them as they come. A press that was a key command never gets here. */
static BOOL keyed(UIViewController<DaisyPadMenu> *menu, NSSet<UIPress *> *presses, BOOL down) {
    if (!menu.isFirstResponder) return NO;                    // a text field in it has them
    for (UIPress *p in presses) {
        if (!p.key) return NO;
        int press = -1;
        switch (p.key.keyCode) {
            case UIKeyboardHIDUsageKeyboardUpArrow: press = PressUp; break;
            case UIKeyboardHIDUsageKeyboardDownArrow: press = PressDown; break;
            case UIKeyboardHIDUsageKeyboardLeftArrow: press = PressLeft; break;
            case UIKeyboardHIDUsageKeyboardRightArrow: press = PressRight; break;
            case UIKeyboardHIDUsageKeyboardReturnOrEnter: case UIKeyboardHIDUsageKeypadEnter: press = PressA; break;
            case UIKeyboardHIDUsageKeyboardEscape: press = PressB; break;
            default: break;
        }
        if (press < 0) return NO;
        if (down) { pressed = CACurrentMediaTime(); [menu padPress:(DaisyPress)press]; }
    }
    return YES;
}

@implementation DaisyPadHints
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.spacing = 18;
    self.isAccessibilityElement = NO;
    self.accessibilityElementsHidden = YES;                   // VoiceOver reads the buttons themselves
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(draw) name:@"DaisyPadsChanged" object:nil];
    return self;
}
- (void)setHints:(NSArray<NSArray *> *)hints { _hints = hints; [self draw]; }
- (void)draw {
    for (UIView *v in self.arrangedSubviews) [v removeFromSuperview];
    self.hidden = !daisy_pad_here();
    if (self.hidden) return;
    for (NSArray *h in _hints) {
        UIImageView *g = [[UIImageView alloc] initWithImage:[daisy_pad_glyph([h[0] intValue]) imageByApplyingSymbolConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17]]];
        UILabel *l = [UILabel new];
        l.text = h[1];
        l.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
        l.textColor = g.tintColor = _ink ?: UIColor.labelColor;
        UIStackView *one = [[UIStackView alloc] initWithArrangedSubviews:@[g, l]];
        one.spacing = 6;
        one.alignment = UIStackViewAlignmentCenter;
        [self addArrangedSubview:one];
    }
}
@end

// ---------------------------------------------------------------- a question

@implementation DaisyAnswer {
@public
    NSString *_title;
    DaisyAnswerKind _kind;
    dispatch_block_t _does;
}
+ (instancetype)named:(NSString *)title kind:(DaisyAnswerKind)kind does:(dispatch_block_t)does {
    DaisyAnswer *a = [DaisyAnswer new];
    a->_title = title;
    a->_kind = kind;
    a->_does = [does copy];
    return a;
}
@end

static UIAlertController *alertOf(DaisyAlertPad *pad, NSString *title, NSString *message, UIAlertControllerStyle style, UIUserInterfaceStyle look) {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:style];
    a.overrideUserInterfaceStyle = look;
    BOOL out = NO;                                            // UIKit takes one that cancels, and throws for a second
    for (DaisyAnswer *one in pad.answers) {
        UIAlertActionStyle kind = one->_kind == AnswerRemoves ? UIAlertActionStyleDestructive : one->_kind == AnswerCancel && !out ? UIAlertActionStyleCancel : UIAlertActionStyleDefault;
        out |= kind == UIAlertActionStyleCancel;
        [a addAction:[UIAlertAction actionWithTitle:one->_title style:kind handler:^(UIAlertAction *x) { (void)x; if (one->_does) one->_does(); }]];
    }
    if (pad.at >= 0) a.preferredAction = a.actions[(NSUInteger)pad.at];
    pad.alert = a;
    objc_setAssociatedObject(a, &padKey, pad, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return a;
}
@implementation DaisyAlertPad
- (NSInteger)least {                                          // the one that changes nothing
    for (NSUInteger i = 0; i < _answers.count; i++) if (_answers[i]->_kind == AnswerCancel) return (NSInteger)i;
    return _answers.count == 1 ? 0 : -1;
}
- (void)end:(NSInteger)i {
    UIAlertController *a = _alert;
    if (i < 0 || a.isBeingDismissed || a.isBeingPresented) return;
    [a.presentingViewController dismissViewControllerAnimated:YES completion:_answers[(NSUInteger)i]->_does];
}
- (void)padPress:(DaisyPress)press {
    if (press == PressA) [self end:_at];
    else if (press == PressB) [self end:self.least];
    else if (_at >= 0 && (press == PressUp || press == PressDown || press == PressLeft || press == PressRight)) {
        int way = press == PressDown || press == PressRight ? 1 : -1;
        NSInteger to = MIN(MAX(_at + way, 0), (NSInteger)_answers.count - 1);
        if (to == _at) return;
        UIAlertController *old = _alert;                      // one on the screen keeps its color where it was, so another takes its place
        UIViewController *over = old.presentingViewController;
        if (!over || old.isBeingPresented || old.isBeingDismissed) return;
        _at = to;
        UIAlertController *next = alertOf(self, old.title, old.message, UIAlertControllerStyleAlert, old.overrideUserInterfaceStyle);
        [UIView performWithoutAnimation:^{ [over dismissViewControllerAnimated:NO completion:^{ [over presentViewController:next animated:NO completion:nil]; }]; }];
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, _answers[(NSUInteger)_at]->_title);
    }
}
@end

/* A number to compare with the one on another device. An alert shows it as small as any title, so it has a sheet. */
@interface DaisyNumber : UIViewController <DaisyPadMenu>
@property(nonatomic) NSString *number, *message;
@property(nonatomic) NSArray<DaisyAnswer *> *answers;
@end
@implementation DaisyNumber { NSMutableArray<UIButton *> *_buttons; UIStackView *_stack; NSInteger _at; BOOL _ring; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.modalInPresentation = YES;                           // it needs an answer
    UIImageView *mark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"lock.shield" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:34 weight:UIImageSymbolWeightMedium]]];
    mark.contentMode = UIViewContentModeCenter;
    UILabel *number = [UILabel new], *text = [UILabel new];
    number.text = _number;
    number.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleLargeTitle] scaledFontForFont:[UIFont monospacedDigitSystemFontOfSize:52 weight:UIFontWeightBold] maximumPointSize:72];
    number.adjustsFontSizeToFitWidth = YES;
    number.accessibilityTraits = UIAccessibilityTraitHeader;
    NSMutableArray *digits = [NSMutableArray array];          // read one by one
    for (NSUInteger i = 0; i < _number.length; i++) if ([_number characterAtIndex:i] != ' ') [digits addObject:[_number substringWithRange:NSMakeRange(i, 1)]];
    number.accessibilityLabel = [digits componentsJoinedByString:@" "];
    text.text = _message;
    text.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    text.textColor = UIColor.secondaryLabelColor;
    text.numberOfLines = 0;
    for (UILabel *l in @[number, text]) { l.textAlignment = NSTextAlignmentCenter; l.adjustsFontForContentSizeCategory = YES; }
    _stack = [[UIStackView alloc] initWithArrangedSubviews:@[mark, number, text]];
    _stack.axis = UILayoutConstraintAxisVertical;
    _stack.spacing = 10;
    [_stack setCustomSpacing:24 afterView:text];
    _buttons = [NSMutableArray array];
    for (NSUInteger i = 0; i < _answers.count; i++) {
        DaisyAnswer *a = _answers[i];
        UIButtonConfiguration *c = a->_kind == AnswerPlain ? daisy_glass_main(UIColor.tintColor, UIColor.whiteColor) : daisy_glass_button(UIColor.labelColor);
        c.title = a->_title;
        c.buttonSize = UIButtonConfigurationSizeLarge;
        UIButton *b = [UIButton buttonWithConfiguration:c primaryAction:nil];
        b.tag = (NSInteger)i;
        b.preferredBehavioralStyle = UIBehavioralStylePad;
        [b addTarget:self action:@selector(tapped:) forControlEvents:UIControlEventTouchUpInside];
        [_buttons addObject:b];
        [_stack addArrangedSubview:b];
    }
    UIScrollView *scroll = [UIScrollView new];                // large text on a phone held sideways
    scroll.alwaysBounceVertical = NO;
    [self.view addSubview:scroll];
    [scroll addSubview:_stack];
    scroll.translatesAutoresizingMaskIntoConstraints = _stack.translatesAutoresizingMaskIntoConstraints = NO;
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide, *in = scroll.contentLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor], [scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor], [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [_stack.topAnchor constraintEqualToAnchor:in.topAnchor constant:30], [_stack.bottomAnchor constraintEqualToAnchor:in.bottomAnchor constant:-20],
        [_stack.leadingAnchor constraintEqualToAnchor:in.leadingAnchor constant:28], [_stack.trailingAnchor constraintEqualToAnchor:in.trailingAnchor constant:-28],
        [_stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-56]]];
    _ring = daisy_pad_here();
    [self mark];
}
- (CGFloat)heightFor:(CGFloat)width { return [_stack systemLayoutSizeFittingSize:CGSizeMake(width - 56, 0) withHorizontalFittingPriority:UILayoutPriorityRequired verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height + 50; }
- (void)mark {
    for (UIButton *b in _buttons) {
        BOOL on = _ring && b.tag == _at;
        b.layer.borderWidth = on ? 3 : 0;
        b.layer.borderColor = [UIColor.labelColor resolvedColorWithTraitCollection:self.traitCollection].CGColor;
        b.layer.cornerRadius = b.bounds.size.height / 2;
    }
}
- (void)viewDidLayoutSubviews { [super viewDidLayoutSubviews]; [self mark]; }
- (BOOL)canBecomeFirstResponder { return YES; }
- (void)viewDidAppear:(BOOL)animated { [super viewDidAppear:animated]; [self becomeFirstResponder]; }
- (NSArray<UIKeyCommand *> *)keyCommands { return daisy_pad_keys(); }
- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event { if (!keyed(self, presses, YES)) [super pressesBegan:presses withEvent:event]; }
- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event { if (!keyed(self, presses, NO)) [super pressesEnded:presses withEvent:event]; }
- (void)tapped:(UIButton *)b { [self end:b.tag]; }
- (void)end:(NSInteger)i {
    if (self.isBeingDismissed) return;
    [self.presentingViewController dismissViewControllerAnimated:YES completion:_answers[(NSUInteger)i]->_does];
}
- (void)padPress:(DaisyPress)press {
    if (press == PressUp || press == PressDown) {
        if (_ring) _at = MIN(MAX(_at + (press == PressDown ? 1 : -1), 0), (NSInteger)_buttons.count - 1);
        _ring = YES;
        [self mark];
        UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, _buttons[(NSUInteger)_at]);
    } else if (press == PressA) [self end:_at];
    else if (press == PressB) for (NSUInteger i = 0; i < _answers.count; i++) if (_answers[i]->_kind == AnswerCancel) { [self end:(NSInteger)i]; return; }
}
@end

void daisy_choose(UIViewController *over, UIView *from, NSString *title, NSString *message, NSArray<DaisyAnswer *> *answers) {
    BOOL menu = from.window != nil && CACurrentMediaTime() - pressed > 1;      // a menu cannot show what a controller has chosen in it
    DaisyAlertPad *pad = [DaisyAlertPad new];
    pad.answers = answers;
    pad.at = menu ? -1 : 0;
    for (NSUInteger i = 0; i < answers.count && !menu; i++) if (answers[i]->_kind != AnswerRemoves) { pad.at = (NSInteger)i; break; }
    UIAlertController *a = alertOf(pad, title, message.length ? message : nil, menu ? UIAlertControllerStyleActionSheet : UIAlertControllerStyleAlert,
        over.traitCollection.userInterfaceStyle);             // dark over a dark game's page, also where the device is light
    a.popoverPresentationController.sourceView = from;
    a.popoverPresentationController.sourceRect = from.bounds;
    [over presentViewController:a animated:YES completion:nil];
}
void daisy_ask(UIViewController *over, NSString *title, NSString *message, NSArray<DaisyAnswer *> *answers) {
    if ([title rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location != NSNotFound) { daisy_choose(over, nil, title, message, answers); return; }
    DaisyNumber *n = [DaisyNumber new];
    n.number = title;
    n.message = message;
    n.answers = answers;
    n.modalPresentationStyle = UIModalPresentationPageSheet;
    __weak DaisyNumber *weak = n;
    n.sheetPresentationController.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"number" resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> c) {
        CGFloat w = weak.view.bounds.size.width;
        return MIN([weak heightFor:w > 200 ? w : 380], c.maximumDetentValue); }]];
    n.sheetPresentationController.prefersEdgeAttachedInCompactHeight = YES;
    [over presentViewController:n animated:YES completion:nil];
}
void daisy_tell(UIViewController *over, NSString *title, NSString *message) { daisy_ask(over, title, message, @[[DaisyAnswer named:@"OK" kind:AnswerPlain does:nil]]); }

// ---------------------------------------------------------------- a table

static id find(UIView *v, Class kind) {
    if ([v isKindOfClass:kind]) return v;
    for (UIView *s in v.subviews) { id found = find(s, kind); if (found) return found; }
    return nil;
}
UITextField *daisy_options_field(void) {
    UITextField *f = [UITextField new];
    f.accessibilityLabel = @"Launch options";
    f.placeholder = @"None";
    f.font = [UIFontMetrics.defaultMetrics scaledFontForFont:[UIFont monospacedSystemFontOfSize:15 weight:UIFontWeightRegular]];
    f.adjustsFontForContentSizeCategory = YES;
    f.clearButtonMode = UITextFieldViewModeWhileEditing;
    f.returnKeyType = UIReturnKeyDone;
    f.autocapitalizationType = UITextAutocapitalizationTypeNone;       // the game gets what was typed
    f.autocorrectionType = UITextAutocorrectionTypeNo;
    f.spellCheckingType = UITextSpellCheckingTypeNo;
    f.smartQuotesType = UITextSmartQuotesTypeNo;
    f.smartDashesType = UITextSmartDashesTypeNo;
    f.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
    f.inlinePredictionType = UITextInlinePredictionTypeNo;
    return f;
}

BOOL daisy_mac_look(void) { return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomMac; }
void daisy_roomy(UITableViewCell *cell) {
    if (!daisy_mac_look()) return;
    if ([(id)cell.contentConfiguration isKindOfClass:UIListContentConfiguration.class]) {
        UIListContentConfiguration *c = (UIListContentConfiguration *)cell.contentConfiguration;
        c.axesPreservingSuperviewLayoutMargins = UIAxisNeither;
        c.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(11, 16, 11, 8);
        cell.contentConfiguration = c;
    } else {
        cell.contentView.preservesSuperviewLayoutMargins = NO;
        cell.contentView.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(11, 16, 11, 16);
    }
}
UIButton *daisy_menu_of(UISegmentedControl *choices) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSUInteger i = 0; i < choices.numberOfSegments; i++) {
        UIAction *a = [UIAction actionWithTitle:[choices titleForSegmentAtIndex:i] image:nil identifier:nil handler:^(UIAction *x) {
            (void)x;
            choices.selectedSegmentIndex = (NSInteger)i;
            [choices sendActionsForControlEvents:UIControlEventValueChanged];
        }];
        a.state = (NSInteger)i == choices.selectedSegmentIndex ? UIMenuElementStateOn : UIMenuElementStateOff;
        [all addObject:a];
    }
    UIButton *b = [UIButton buttonWithConfiguration:UIButtonConfiguration.plainButtonConfiguration primaryAction:nil];
    b.preferredBehavioralStyle = UIBehavioralStylePad;
    b.menu = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsSingleSelection children:all];
    b.showsMenuAsPrimaryAction = b.changesSelectionAsPrimaryAction = YES;
    b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentTrailing;
    b.frame = CGRectMake(0, 0, 130, 34);
    return b;
}

@implementation DaisyPadTable { UIView *_ring; }
- (BOOL)canBecomeFirstResponder { return YES; }
- (void)viewDidAppear:(BOOL)animated { [super viewDidAppear:animated]; [self becomeFirstResponder]; [self mark:NO]; }
- (NSArray<UIKeyCommand *> *)keyCommands { return daisy_pad_keys(); }
- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event { if (!keyed(self, presses, YES)) [super pressesBegan:presses withEvent:event]; }
- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event { if (!keyed(self, presses, NO)) [super pressesEnded:presses withEvent:event]; }
- (void)scrollViewWillBeginDragging:(UIScrollView *)s { (void)s; _at = nil; [self mark:NO]; }
- (void)viewDidLayoutSubviews { [super viewDidLayoutSubviews]; if (_at) [self mark:NO]; }
- (void)setAt:(NSIndexPath *)at { _at = at; [self mark:NO]; }
- (void)mark:(BOOL)moved {
    UITableView *t = self.tableView;
    if (_at && (_at.section >= t.numberOfSections || _at.row >= [t numberOfRowsInSection:_at.section])) _at = nil;
    _ring.hidden = !_at;
    if (!_at) return;
    if (!_ring) {
        _ring = [UIView new];
        _ring.userInteractionEnabled = NO;
        _ring.layer.borderWidth = 3;
        _ring.layer.cornerRadius = 20;
        _ring.layer.cornerCurve = kCACornerCurveContinuous;
        [t addSubview:_ring];
    }
    if (moved) [t scrollToRowAtIndexPath:_at atScrollPosition:UITableViewScrollPositionNone animated:NO];
    UITableViewCell *cell = [t cellForRowAtIndexPath:_at];
    _ring.layer.borderColor = [t.tintColor resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    _ring.frame = cell ? CGRectInset([t convertRect:cell.bounds fromView:cell], -2, -1) : CGRectZero;
    [t bringSubviewToFront:_ring];
    if (moved && cell) UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, cell);
}
- (void)goBack {
    if (self.navigationController.viewControllers.count > 1) { [self.navigationController popViewControllerAnimated:YES]; return; }
    UIBarButtonItem *done = self.navigationItem.rightBarButtonItem;
    if (done.primaryAction) [done.primaryAction performWithSender:done target:nil];
    else if (done.action) [UIApplication.sharedApplication sendAction:done.action to:done.target from:done forEvent:nil];
    else [self dismissViewControllerAnimated:YES completion:nil];
}
- (void)padPress:(DaisyPress)press {
    UITableView *t = self.tableView;
    if (press == PressB || press == PressMenu) { [self goBack]; return; }
    if (!_at) {
        if (_above && _above(press)) return;
        for (NSInteger s = 0; s < t.numberOfSections && !_at; s++) if ([t numberOfRowsInSection:s]) _at = [NSIndexPath indexPathForRow:0 inSection:s];
        [self mark:YES];
        return;
    }
    NSInteger s = _at.section, r = _at.row;
    if (press == PressDown) {
        r++;
        while (s < t.numberOfSections && r >= [t numberOfRowsInSection:s]) { s++; r = 0; }
        if (s < t.numberOfSections) _at = [NSIndexPath indexPathForRow:r inSection:s];
        [self mark:YES];
    } else if (press == PressUp) {
        r--;
        while (s >= 0 && r < 0) if (--s >= 0) r = [t numberOfRowsInSection:s] - 1;
        if (s >= 0) _at = [NSIndexPath indexPathForRow:r inSection:s];
        else {
            [t setContentOffset:CGPointMake(0, -t.adjustedContentInset.top) animated:YES];       // what is over the first row
            if (_above) { _at = nil; _above(PressUp); }
        }
        [self mark:s >= 0];
    } else if (press == PressA || press == PressLeft || press == PressRight) {
        UITableViewCell *cell = [t cellForRowAtIndexPath:_at];
        UIView *in = cell.accessoryView ?: cell.contentView;
        UISwitch *onOff = find(in, UISwitch.class);
        UISegmentedControl *choice = find(in, UISegmentedControl.class);
        UISlider *slider = find(in, UISlider.class);
        UIButton *menu = [in isKindOfClass:UIButton.class] && ((UIButton *)in).changesSelectionAsPrimaryAction ? (UIButton *)in : nil;
        int way = press == PressRight ? 1 : press == PressLeft ? -1 : 0;
        if (onOff && !way) { if (onOff.enabled) { [onOff setOn:!onOff.on animated:YES]; [onOff sendActionsForControlEvents:UIControlEventValueChanged]; } }
        else if (choice) {
            NSInteger n = (NSInteger)choice.numberOfSegments, i = choice.selectedSegmentIndex + (way ?: 1);
            if (!way) i %= n;
            if (choice.enabled && i >= 0 && i < n) { choice.selectedSegmentIndex = i; [choice sendActionsForControlEvents:UIControlEventValueChanged]; }
        } else if (menu) {                                    // a controller goes through the choices without opening the menu
            NSArray<UIAction *> *all = (NSArray<UIAction *> *)menu.menu.children;
            NSInteger n = (NSInteger)all.count, i = 0;
            while (i < n && all[(NSUInteger)i].state != UIMenuElementStateOn) i++;
            i = way ? i + way : (i + 1) % MAX(n, 1);
            if (menu.enabled && i >= 0 && i < n) {
                for (UIAction *x in all) x.state = x == all[(NSUInteger)i] ? UIMenuElementStateOn : UIMenuElementStateOff;
                menu.menu = [menu.menu menuByReplacingChildren:all];
                [all[(NSUInteger)i] performWithSender:menu target:nil];
            }
        } else if (slider && way && slider.enabled) {
            [slider setValue:slider.value + (float)way * (slider.maximumValue - slider.minimumValue) / 16 animated:YES];
            [slider sendActionsForControlEvents:UIControlEventValueChanged];
        } else if (!way && !onOff && cell.selectionStyle != UITableViewCellSelectionStyleNone && cell.userInteractionEnabled)
            [t.delegate tableView:t didSelectRowAtIndexPath:_at];
    }
}
@end
