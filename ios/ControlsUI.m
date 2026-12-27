#import "ControlsUI.h"
#import "TouchDeck.h"
#import "PadMenu.h"
#import "LaunchOptions.h"
#import "Launcher.h"

#ifdef DAISY_LIBRARY_HOST
static const BOOL many = YES;                               // games that could share a profile
static NSArray<DaisyControlGame *> *games(void) { return daisy_library_controls(); }
#else
static const BOOL many = NO;
static NSArray<DaisyControlGame *> *games(void) { return @[daisy_controls_playing()]; }
#endif

@implementation DaisyControlGame
- (DaisyProfile *)used { return [daisy_controls() usedBy:_ident start:_start]; }
@end

DaisyControls *daisy_controls_kept;                         // a test starts again with another
DaisyControls *daisy_controls(void) {
    if (daisy_controls_kept) return daisy_controls_kept;
    NSMutableArray *decks = [NSMutableArray array];
    for (NSString *n in [DaisyDeck presets]) if ([DaisyDeck preset:n].count) [decks addObject:@[n, [DaisyDeck titleOf:n] ?: n, [DaisyDeck preset:n], @([DaisyDeck hasPad:n])]];
    daisy_controls_kept = [[DaisyControls alloc] initWithDefaults:NSUserDefaults.standardUserDefaults decks:decks globalName:many ? @"Global" : @"Default"];
    if (many) daisy_controls_kept.here = ^{
        NSMutableSet *all = [NSMutableSet setWithObject:daisy_controls_playing().ident ?: @""];
        for (DaisyControlGame *g in games()) [all addObject:g.ident];
        return (NSSet<NSString *> *)all;
    };
    return daisy_controls_kept;
}
DaisyControlGame *daisy_controls_playing(void) {
    DaisyControlGame *g = [DaisyControlGame new];
    NSBundle *b = NSBundle.mainBundle;                      // the chosen game's package in the library (runtime/game_library.h)
    g.ident = b.bundleIdentifier ?: @"game";
    g.title = daisy_launch_name ?: [b objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?: @"This Game";
    const char *built = daisy_built_options();
    NSString *why = nil, *exe = [b objectForInfoDictionaryKey:DaisyProgramKey] ?: [daisy_game_defaults() stringForKey:DaisyProgramKey];
    g.start = daisy_controls_start(exe, [b objectForInfoDictionaryKey:DaisyControlsStartKey], daisy_own_options() ?: built ? @(built) : nil, &why);
    if (![daisy_controls() profile:g.start]) g.start = why = nil;
    g.why = why;
    return g;
}
NSString *daisy_controls_of(DaisyControlGame *g) {
    BOOL told = g.start && ![daisy_controls() choiceOf:g.ident];
    return told ? [g.used.name stringByAppendingString:@", recommended"] : g.used.name;
}

// ---------------------------------------------------------------- rows

@interface DaisyControlsRow : NSObject
@property(nonatomic) NSString *title, *detail, *symbol;
@property(nonatomic) UIView *control, *view;
@property(nonatomic) BOOL more, on, removes, strong;        /* leads on; is the chosen one; takes something away; does something here */
@property(nonatomic, copy) dispatch_block_t does;
@end
@implementation DaisyControlsRow
+ (DaisyControlsRow *)named:(NSString *)title detail:(NSString *)detail symbol:(NSString *)symbol does:(dispatch_block_t)does {
    DaisyControlsRow *r = [DaisyControlsRow new];
    r.title = title; r.detail = detail; r.symbol = symbol; r.does = does;
    return r;
}
@end

/* Sections of rows, @[title, @[row, …], note], that look like those of ios/LibraryUI.m. */
@interface DaisyControlsPage : DaisyPadTable
@property(nonatomic) NSArray<NSArray *> *groups;
@property(nonatomic) BOOL quiet;                            /* a change of its own, which its rows show already */
- (void)look;
@end
@implementation DaisyControlsPage
- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(changed) name:DaisyControlsChanged object:nil];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    UIViewController *first = self.navigationController.viewControllers.firstObject;
    if (first != self) self.view.backgroundColor = first.view.backgroundColor;      // over a game the sheet has a colour of its own (ios/TouchController.m)
    [self look];
}
- (void)changed { if (!_quiet && self.view.window) [self look]; }
- (void)look { }
- (void)setGroups:(NSArray<NSArray *> *)groups { _groups = groups; [self.tableView reloadData]; self.at = self.at; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)t { (void)t; return (NSInteger)_groups.count; }
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s { (void)t; return (NSInteger)[_groups[(NSUInteger)s][1] count]; }
- (NSString *)words:(NSUInteger)i section:(NSInteger)s { NSString *w = _groups[(NSUInteger)s].count > i ? _groups[(NSUInteger)s][i] : nil; return w.length ? w : nil; }
- (NSString *)tableView:(UITableView *)t titleForHeaderInSection:(NSInteger)s { (void)t; return [self words:0 section:s]; }
- (NSString *)tableView:(UITableView *)t titleForFooterInSection:(NSInteger)s { (void)t; return [self words:2 section:s]; }
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)at {
    (void)t;
    DaisyControlsRow *r = _groups[(NSUInteger)at.section][1][(NSUInteger)at.row];
    UITableViewCell *cell = [UITableViewCell new];
    if (r.view) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        r.view.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:r.view];
        UILayoutGuide *edge = cell.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[[r.view.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor], [r.view.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor],
            [r.view.leadingAnchor constraintEqualToAnchor:edge.leadingAnchor], [r.view.trailingAnchor constraintEqualToAnchor:edge.trailingAnchor], [r.view.heightAnchor constraintGreaterThanOrEqualToConstant:48]]];
        return cell;
    }
    UIListContentConfiguration *c = r.detail.length > 26 || self.traitCollection.preferredContentSizeCategory >= UIContentSizeCategoryAccessibilityMedium
        ? UIListContentConfiguration.subtitleCellConfiguration : UIListContentConfiguration.valueCellConfiguration;
    c.text = r.title;
    c.secondaryText = r.detail;
    c.secondaryTextProperties.color = UIColor.secondaryLabelColor;
    c.image = r.symbol ? [UIImage systemImageNamed:r.symbol] : nil;
    c.imageProperties.reservedLayoutSize = CGSizeMake(28, 0);
    if (r.control) { c.textProperties.numberOfLines = 1; c.textProperties.adjustsFontSizeToFitWidth = YES; c.textProperties.minimumScaleFactor = .7; }
    c.textProperties.color = r.removes ? UIColor.systemRedColor : r.strong ? UIColor.tintColor : UIColor.labelColor;
    c.imageProperties.tintColor = r.removes ? UIColor.systemRedColor : UIColor.tintColor;
    cell.contentConfiguration = c;
    cell.accessoryView = r.control;
    r.control.accessibilityLabel = r.title;
    cell.accessoryType = r.on ? UITableViewCellAccessoryCheckmark : r.more ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
    cell.selectionStyle = r.does ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    if (r.does) cell.accessibilityTraits = UIAccessibilityTraitButton | (r.on ? UIAccessibilityTraitSelected : 0);
    return cell;
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)at {
    [t deselectRowAtIndexPath:at animated:YES];
    DaisyControlsRow *r = _groups[(NSUInteger)at.section][1][(NSUInteger)at.row];
    if (r.does) { [self.view endEditing:YES]; r.does(); }       // a name that is still being typed counts first
}
@end

NSString *daisy_controls_symbol(DaisyProfile *p) {
    return !p.deck.count ? @"gamecontroller" : p.pad ? @"rectangle.3.group" : @"keyboard";
}
static NSString *symbolOf(DaisyProfile *p) { return many && [p.ident isEqual:DaisyGlobal] ? @"globe" : daisy_controls_symbol(p); }
static NSArray<NSString *> *usersOf(NSString *ident, NSArray<DaisyControlGame *> *all) {
    NSMutableArray *names = [NSMutableArray array];
    for (DaisyControlGame *g in all) if ([g.used.ident isEqual:ident]) [names addObject:g.title];
    return names;
}

// ---------------------------------------------------------------- one profile

@interface DaisyProfilePage : DaisyControlsPage <UITextFieldDelegate>
@property(nonatomic) NSString *ident;
@end
@implementation DaisyProfilePage { UITextField *_name; UISegmentedControl *_mode; UISwitch *_pad, *_float, *_haptics; UISlider *_opacity; UILabel *_percent; }
- (UISwitch *)toggle:(BOOL)on { UISwitch *s = [UISwitch new]; s.on = on; [s addTarget:self action:@selector(tuned) forControlEvents:UIControlEventValueChanged]; return s; }
- (void)look {
    DaisyControls *all = daisy_controls();
    DaisyProfile *p = [all profile:_ident];
    if (!p) { if (self.navigationController.topViewController == self) [self.navigationController popViewControllerAnimated:YES]; return; }
    __weak typeof(self) weak = self;
    BOOL global = [_ident isEqual:DaisyGlobal], mine = !global && !p.fixed;
    self.title = p.name;
    NSMutableArray *groups = [NSMutableArray array];
    if (mine) {
        _name = [UITextField new];
        _name.text = p.name;
        _name.accessibilityLabel = @"Name";
        _name.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        _name.adjustsFontForContentSizeCategory = YES;
        _name.clearButtonMode = UITextFieldViewModeWhileEditing;
        _name.returnKeyType = UIReturnKeyDone;
        _name.delegate = self;
        DaisyControlsRow *field = [DaisyControlsRow new];
        field.view = _name;
        [groups addObject:@[@"Name", @[field]]];
    } else _name = nil;

    _mode = [[UISegmentedControl alloc] initWithItems:@[@"Always", @"Auto", @"Minimal", @"Off"]];
    _mode.selectedSegmentIndex = p.mode;
    [_mode addTarget:self action:@selector(tuned) forControlEvents:UIControlEventValueChanged];
    _pad = [self toggle:p.pad];
    _float = [self toggle:p.floats];
    _haptics = [self toggle:p.haptics];
    _opacity = [UISlider new];
    _opacity.minimumValue = .05f;
    _opacity.value = (float)p.opacity;
    _opacity.accessibilityLabel = @"Opacity";
    [_opacity addTarget:self action:@selector(tuned) forControlEvents:UIControlEventValueChanged];
    _percent = [UILabel new];
    _percent.font = [UIFont monospacedDigitSystemFontOfSize:[UIFont preferredFontForTextStyle:UIFontTextStyleBody].pointSize weight:UIFontWeightRegular];
    _percent.textColor = UIColor.secondaryLabelColor;
    _percent.textAlignment = NSTextAlignmentRight;
    _percent.text = [NSString stringWithFormat:@"%.0f%%", p.opacity * 100];
    [_percent.widthAnchor constraintEqualToConstant:52].active = YES;
    UILabel *word = [UILabel new];
    word.text = @"Opacity";
    word.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    [word setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *line = [[UIStackView alloc] initWithArrangedSubviews:@[word, _opacity, _percent]];
    line.spacing = 14;
    line.alignment = UIStackViewAlignmentCenter;
    DaisyControlsRow *(^row)(NSString *, UIView *) = ^(NSString *title, UIView *control) {
        DaisyControlsRow *r = [DaisyControlsRow named:title detail:nil symbol:nil does:nil];
        r.control = control;
        return r;
    };
    DaisyControlsRow *opacity = [DaisyControlsRow new];
    opacity.view = line;
    for (UIControl *c in @[_mode, _pad, _float, _haptics, _opacity]) c.enabled = !p.fixed;
    NSString *note = p.fixed ? @"This one comes with Transplant and stays as it is. Duplicate it to make it your own." :
        [NSString stringWithFormat:@"To move, resize or add controls, open a game that uses %@, tap the gear and choose Edit Layout.", many ? @"this profile" : @"it"];
    [groups addObject:@[@"Controls", @[row(@"Show", _mode), row(@"Gamepad", _pad),
        [DaisyControlsRow named:@"Trackpad and Keys" detail:p.deck.count ? @"On" : @"None" symbol:nil does:nil],
        row(@"Floating Sticks", _float), opacity, row(@"Haptics", _haptics)], note]];

    if (many) {
        NSMutableArray *rows = [NSMutableArray array];
        for (DaisyControlGame *g in games()) if ([g.used.ident isEqual:_ident]) {
            DaisyControlsRow *r = [DaisyControlsRow named:g.title detail:nil symbol:nil does:^{ [weak.navigationController pushViewController:daisy_controls_picker(g) animated:YES]; }];
            r.more = YES;
            [rows addObject:r];
        }
        if (!rows.count) [rows addObject:[DaisyControlsRow named:@"No game" detail:nil symbol:nil does:nil]];
        [groups addObject:@[@"Used by", rows, global ? @"Every game uses Global until you choose something else on its page. A change here changes them all." :
            rows.count > 1 ? @"A change here changes all of these games." : @"Choose a profile on a game’s page, under Controls."]];
    }
    NSMutableArray *last = [NSMutableArray array];
    DaisyControlsRow *copy = [DaisyControlsRow named:@"Duplicate" detail:nil symbol:@"plus.square.on.square" does:^{ [weak duplicate]; }];
    copy.strong = YES;
    [last addObject:copy];
    DaisyControlsRow *use = [DaisyControlsRow named:global ? [@"Reset " stringByAppendingString:p.name] : many ? @"Use as Global" : @"Use as Default" detail:nil
                                             symbol:global ? @"arrow.uturn.backward" : symbolOf(all.global) does:^{ [weak makeGlobal]; }];
    use.strong = YES;
    if (!global || ![p same:all.fixed.firstObject]) [last addObject:use];
    if (mine) {
        DaisyControlsRow *drop = [DaisyControlsRow named:@"Delete Profile" detail:nil symbol:@"trash" does:^{ [weak drop]; }];
        drop.removes = YES;
        [last addObject:drop];
    }
    [groups addObject:@[@"", last]];
    self.groups = groups;
}
- (void)tuned {
    DaisyProfile *p = [daisy_controls() profile:_ident];
    if (!p || p.fixed) return;
    p.mode = (int)_mode.selectedSegmentIndex;
    p.pad = _pad.on; p.floats = _float.on; p.haptics = _haptics.on;
    p.opacity = _opacity.value;
    _percent.text = [NSString stringWithFormat:@"%.0f%%", p.opacity * 100];
    self.quiet = YES;                                       // the rows would be made again under the finger
    [daisy_controls() keep:p];
    self.quiet = NO;
}
- (void)duplicate {
    DaisyProfile *p = [daisy_controls() profile:_ident];
    if (!p) return;
    DaisyProfilePage *page = [DaisyProfilePage new];
    page.ident = [daisy_controls() add:p named:[p.name stringByAppendingString:@" Copy"]].ident;
    [self.navigationController pushViewController:page animated:YES];
}
- (void)makeGlobal {
    __weak typeof(self) weak = self;
    DaisyControls *all = daisy_controls();
    DaisyProfile *p = [all profile:_ident];
    BOOL reset = [_ident isEqual:DaisyGlobal];
    NSString *name = all.global.name, *to = reset ? all.fixed.firstObject.ident : _ident;
    daisy_ask(self, reset ? [NSString stringWithFormat:@"Reset %@?", name] : [NSString stringWithFormat:@"Use %@ as %@?", p.name, name],
        [NSString stringWithFormat:@"%@ gets %@. What it is now stays as a profile of yours, if you changed it.", many ? @"Every game without a profile of its own" : name, reset ? @"the standard gamepad again" : @"these controls"], @[
        [DaisyAnswer named:reset ? @"Reset" : [@"Use as " stringByAppendingString:name] kind:AnswerPlain does:^{
            NSString *kept = [daisy_controls() makeGlobal:to];
            if (weak && kept) daisy_tell(weak, [NSString stringWithFormat:@"%@ has changed", name], [NSString stringWithFormat:@"What it was is kept as “%@”.", kept]);
        }],
        [DaisyAnswer named:@"Cancel" kind:AnswerCancel does:nil]]);
}
- (void)drop {
    __weak typeof(self) weak = self;
    DaisyControls *all = daisy_controls();
    NSUInteger n = [all gamesOf:_ident].count;
    daisy_ask(self, [NSString stringWithFormat:@"Delete %@?", [all profile:_ident].name], !many ? @"Its layout and keys are lost." : !n ? @"No game uses it. Its layout and keys are lost." :
        [NSString stringWithFormat:@"%@ then has what is recommended for it, or Global. This cannot be undone.", n == 1 ? [all titleOf:[all gamesOf:_ident].firstObject] : [NSString stringWithFormat:@"Each of its %lu games", (unsigned long)n]], @[
        [DaisyAnswer named:@"Keep It" kind:AnswerCancel does:nil],
        [DaisyAnswer named:@"Delete Profile" kind:AnswerRemoves does:^{ typeof(self) me = weak; if (me) [daisy_controls() remove:me.ident]; }]]);      // look closes the page
}
- (BOOL)textFieldShouldReturn:(UITextField *)f { [f resignFirstResponder]; return NO; }
- (BOOL)textField:(UITextField *)f shouldChangeCharactersInRange:(NSRange)range replacementString:(NSString *)t { return !t.length || f.text.length - range.length + t.length <= 40; }
- (void)textFieldDidEndEditing:(UITextField *)f {
    if (![daisy_controls() profile:_ident]) return;
    if (![f.text isEqual:[daisy_controls() profile:_ident].name]) [daisy_controls() rename:_ident to:f.text];
    self.title = f.text = [daisy_controls() profile:_ident].name;
}
- (void)padPress:(DaisyPress)press {
    if (press == PressA && _name.isFirstResponder) [_name resignFirstResponder];       // also what Return on a keyboard comes as
    else if (press == PressA && _name && self.at && !self.at.section) [_name becomeFirstResponder];
    else [super padPress:press];
}
@end

// ---------------------------------------------------------------- all of them

@interface DaisyControlsList : DaisyControlsPage
@end
@implementation DaisyControlsList
- (void)viewDidLoad { [super viewDidLoad]; self.title = many ? @"Controls" : @"Profiles"; }
- (void)look {
    __weak typeof(self) weak = self;
    DaisyControls *all = daisy_controls();
    NSArray<DaisyControlGame *> *here = games();
    DaisyControlsRow *(^row)(DaisyProfile *) = ^(DaisyProfile *p) {
        NSArray *users = usersOf(p.ident, here);
        NSString *detail = !many ? users.count ? @"In use" : nil : [p.ident isEqual:DaisyGlobal] && users.count > 2 ? [NSString stringWithFormat:@"%lu games", (unsigned long)users.count] : users.count ? [users componentsJoinedByString:@", "] : nil;
        NSString *ident = p.ident;
        DaisyControlsRow *r = [DaisyControlsRow named:p.name detail:detail symbol:symbolOf(p) does:^{ [weak open:ident]; }];
        r.more = YES;
        return r;
    };
    NSMutableArray *mine = [NSMutableArray array], *fixed = [NSMutableArray array];
    for (DaisyProfile *p in all.made) [mine addObject:row(p)];
    for (DaisyProfile *p in all.fixed) [fixed addObject:row(p)];
    DaisyControlsRow *new = [DaisyControlsRow named:@"New Profile" detail:nil symbol:@"plus" does:^{ [weak make]; }];
    new.strong = YES;
    [mine addObject:new];
    self.groups = @[@[many ? @"Every game" : @"", @[row(all.global)], many ? @"A game uses Global until you choose something else on its page." : @"What the game uses until you choose something else."],
        @[@"Your profiles", mine, many ? @"Several games can share one." : @""],
        @[@"Included with Transplant", fixed, @"To change one of these, duplicate it."]];
}
- (void)make {                                               // it starts as one of those that are there, and all of it can be changed
    __weak typeof(self) weak = self;
    NSMutableArray *answers = [NSMutableArray array];
    DaisyControls *all = daisy_controls();
    for (DaisyProfile *p in [@[all.global] arrayByAddingObjectsFromArray:all.fixed])
        [answers addObject:[DaisyAnswer named:p.fixed ? p.name : [@"Copy of " stringByAppendingString:p.name] kind:AnswerPlain does:^{ [weak open:[daisy_controls() add:p named:@"My Controls"].ident]; }]];
    [answers addObject:[DaisyAnswer named:@"Cancel" kind:AnswerCancel does:nil]];
    daisy_ask(self, @"Start with", @"Any of them can have gamepad buttons, a trackpad and keys. Add and move them in a game, with Edit Layout.", answers);
}
- (void)open:(NSString *)ident {
    DaisyProfilePage *p = [DaisyProfilePage new];
    p.ident = ident;
    [self.navigationController pushViewController:p animated:YES];
}
@end

// ---------------------------------------------------------------- which one a game uses

@interface DaisyControlsPicker : DaisyControlsPage
@property(nonatomic) DaisyControlGame *game;
@end
@implementation DaisyControlsPicker
- (void)viewDidLoad { [super viewDidLoad]; self.title = many ? @"Controls" : @"Profile"; }
- (void)look {
    __weak typeof(self) weak = self;
    DaisyControls *all = daisy_controls();
    DaisyControlGame *g = _game;
    NSString *choice = [all choiceOf:g.ident], *used = g.used.ident;
    BOOL told = g.start && !choice;
    DaisyControlsRow *(^row)(DaisyProfile *) = ^(DaisyProfile *p) {
        NSArray *others = [all gamesOf:p.ident];
        others = [others filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF != %@", g.ident]];
        NSString *ident = p.ident, *with = others.count == 1 ? [@"Also " stringByAppendingString:[all titleOf:others[0]]] : others.count ? [NSString stringWithFormat:@"Also %lu other games", (unsigned long)others.count] : nil;
        DaisyControlsRow *r = [DaisyControlsRow named:p.name detail:p.fixed || !many ? nil : with symbol:symbolOf(p) does:^{ [daisy_controls() switch:ident for:g.ident title:g.title start:g.start]; [weak look]; }];
        r.on = !told && [used isEqual:p.ident];
        return r;
    };
    NSMutableArray *groups = [NSMutableArray array], *mine = [NSMutableArray array], *fixed = [NSMutableArray array];
    if (g.start) {
        DaisyProfile *p = [all profile:g.start];
        DaisyControlsRow *r = [DaisyControlsRow named:p.name detail:nil symbol:symbolOf(p) does:^{ [daisy_controls() choose:nil for:g.ident title:nil]; [weak look]; }];
        r.on = told;
        [groups addObject:@[@"Recommended for this game", @[r], g.why ?: @""]];
    }
    DaisyProfile *global = all.global;
    [groups addObject:@[many ? @"Same as other games" : @"", @[row(global)], many ? @"Global is for every game that has nothing else. Change it once and they all change." : @""]];
    for (DaisyProfile *p in all.made) [mine addObject:row(p)];
    for (DaisyProfile *p in all.fixed) [fixed addObject:row(p)];
    DaisyControlsRow *new = [DaisyControlsRow named:many ? @"New for This Game" : @"New Profile" detail:nil symbol:@"plus" does:^{
        NSString *made = [daisy_controls() add:g.used named:many ? g.title : @"My Controls"].ident;
        [daisy_controls() choose:made for:g.ident title:g.title];
        [weak look];
    }];
    new.strong = YES;
    [mine addObject:new];
    [groups addObject:@[@"Your profiles", mine, @"A new one starts as a copy of what the game uses now."]];
    [groups addObject:@[@"Included with Transplant", fixed, @"These stay as they are. If you change something while you play with one, it becomes a profile of your own."]];
    DaisyControlsRow *manage = [DaisyControlsRow named:@"Manage Profiles" detail:nil symbol:@"slider.horizontal.3" does:^{ [weak.navigationController pushViewController:daisy_controls_list() animated:YES]; }];
    manage.more = YES;
    [groups addObject:@[@"", @[manage]]];
    self.groups = groups;
}
@end
UIViewController *daisy_controls_picker(DaisyControlGame *game) { DaisyControlsPicker *p = [DaisyControlsPicker new]; p.game = game; return p; }
UIViewController *daisy_controls_list(void) { return [DaisyControlsList new]; }

// ---------------------------------------------------------------- which one is a tap away

@interface DaisyControlsSwitch : DaisyControlsPage
@property(nonatomic) NSArray<DaisyProfile *> *profiles;
@property(nonatomic) NSString *other;                       /* nil: no button */
@property(nonatomic, copy) void (^pair)(NSString *ident);
@end
@implementation DaisyControlsSwitch
- (void)viewDidLoad { [super viewDidLoad]; self.title = @"Quick Switch"; }
- (void)look {
    __weak typeof(self) weak = self;
    NSString *now = daisy_controls_playing().used.ident;
    DaisyControlsRow *(^row)(NSString *, NSString *, NSString *) = ^(NSString *title, NSString *symbol, NSString *ident) {
        DaisyControlsRow *r = [DaisyControlsRow named:title detail:nil symbol:symbol does:^{ weak.other = ident; weak.pair(ident); [weak look]; }];
        r.on = ident == weak.other || [ident isEqual:weak.other];
        return r;
    };
    NSMutableArray *rows = [NSMutableArray array];
    for (DaisyProfile *p in _profiles) if (![p.ident isEqual:now]) [rows addObject:row(p.name,symbolOf(p),p.ident)];
    self.groups = @[@[[NSString stringWithFormat:@"From %@ to",daisy_controls_playing().used.name],rows,@"Tap the two arrows beside the settings button to change to this one, and again to change back. Hold them for all of your profiles."],
                    @[@"",@[row(@"No Button",@"eye.slash",nil)]]];
}
@end
UIViewController *daisy_controls_switch(NSArray<DaisyProfile *> *profiles, NSString *other, void (^pair)(NSString *)) {
    DaisyControlsSwitch *p = [DaisyControlsSwitch new];
    p.profiles = profiles; p.other = other; p.pair = pair;
    return p;
}
