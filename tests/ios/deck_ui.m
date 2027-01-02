// The deck of ios/TouchDeck.m with recorded keys and mouse: tests/ios/deck_ui.sh mac, or deck_ui.sh <booted simulator UDID>.
// With a folder as the argument it also draws its pictures there.
#import <UIKit/UIKit.h>
#include <assert.h>

static NSMutableString *sent;                             // "+57 -57": virtual keys in hex, "w1": the wheel
static double wentX, wentY; static int mode = 1; static CGPoint pointer = {100,100}; static int doubles; static uint64_t frames;
uint64_t daisy_frames(void) { return frames; }
double daisy_step(void) { return 1./60; }
static void sink_key(int vk, int down, int twice) { [sent appendFormat:@"%s%s%x",sent.length ? " " : "",down ? "+" : "-",vk]; doubles += twice; }
static void sink_move(double dx, double dy) { wentX += dx; wentY += dy; }
static void sink_wheel(int n) { [sent appendFormat:@"%sw%d",sent.length ? " " : "",n]; }
static int sink_pointer(UIWindow *to, CGPoint *at) { *at = pointer; return mode; }
// The app picks one of its two runtimes the same way.
#define DAISY_DECK_SINKS 1
#import "../../ios/TouchDeck.m"

@interface Finger : NSObject
@property CGPoint point;
@property NSTimeInterval timestamp;
@end
@implementation Finger
- (UITouchType)type { return UITouchTypeDirect; }
- (CGPoint)locationInView:(UIView *)view { return self.point; }
@end
@interface Event : NSObject
@property UIEventButtonMask buttonMask;
@end
@implementation Event
@end

static DaisyDeck *deck; static double now = 1000; static int changes, choices;
static void settle(double s) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }
static Finger *down(CGFloat x, CGFloat y) {
    Finger *f = [Finger new]; f.point = CGPointMake(x,y); f.timestamp = now;
    assert([deck hitTest:f.point withEvent:nil] == deck);
    [deck touchesBegan:(id)[NSSet setWithObject:f] withEvent:nil];
    return f;
}
static void go(Finger *f, CGFloat x, CGFloat y) { now += .016; f.point = CGPointMake(x,y); f.timestamp = now; [deck touchesMoved:(id)[NSSet setWithObject:f] withEvent:nil]; }
static void slide(Finger *f, CGFloat dx, CGFloat dy, int steps) { for (int i=0; i<steps; i++) go(f,f.point.x+dx/steps,f.point.y+dy/steps); }
static void up(Finger *f, double after) { now += after; f.timestamp = now; [deck touchesEnded:(id)[NSSet setWithObject:f] withEvent:nil]; }
static void cancel(Finger *f) { [deck touchesCancelled:(id)[NSSet setWithObject:f] withEvent:nil]; }
static void expect(NSString *want, int line) { if (![sent isEqual:want]) { fprintf(stderr,"line %d: the game got %s, not %s\n",line,sent.UTF8String,want.UTF8String); abort(); } [sent setString:@""]; }
#define EXPECT(s) expect(s,__LINE__)
static DeckItem *item(NSString *name) { for (DeckItem *i in [deck valueForKey:@"_items"]) if ([[i title] isEqual:name]) return i; fprintf(stderr,"no %s\n",name.UTF8String); abort(); }
static CGPoint mid(NSString *name) { return item(name).center; }
static Finger *press(NSString *name) { CGPoint p = mid(name); return down(p.x,p.y); }
static Finger *padDown(CGFloat dx, CGFloat dy) { CGPoint p = mid(@"Trackpad"); return down(p.x+dx,p.y+dy); }
static void nothingHeld(void) { BOOL want[Codes]; [deck wanted:want]; for (int i=0; i<Codes; i++) assert(!want[i]); assert(!deck.held); }

static void checkKeys(void) {
    deck.layout = [DaisyDeck preset:@"wasd"];
    Finger *a = press(@"W key"); EXPECT(@"+57"); assert(deck.held);
    Finger *b = press(@"Space key"); EXPECT(@"+20");
    settle(.08);
    CGPoint d = mid(@"D key");                             // from W to D without lifting, by way of S
    go(a,mid(@"S key").x,mid(@"S key").y); EXPECT(@"-57 +53"); settle(.08);
    go(a,d.x,d.y); EXPECT(@"-53 +44"); settle(.08);
    go(a,d.x+400,20); EXPECT(@"");                         // off every key: it still holds the last
    up(a,.1); EXPECT(@"-44"); up(b,.1); EXPECT(@"-20"); nothingHeld();
    // a quick tap stays down long enough to be seen
    a = press(@"E key"); up(a,.01); EXPECT(@"+45"); settle(.1); EXPECT(@"-45");
    // and until two frames were drawn, where frames are counted
    frames = 10; a = press(@"E key"); up(a,.01); settle(.08); EXPECT(@"+45"); frames = 12; settle(.03); EXPECT(@"-45"); frames = 0;
    // pressed twice quickly: two presses
    a = press(@"E key"); up(a,.01); b = press(@"E key"); EXPECT(@"+45 -45 +45"); settle(.08); up(b,.1); EXPECT(@"-45");
    // two fingers on one key: down until both are gone
    a = press(@"W key"); b = press(@"W key"); settle(.08); up(a,.1); EXPECT(@"+57"); up(b,.1); EXPECT(@"-57");
    // a near miss is the nearest key's; far away is the game's
    CGRect esc = item(@"Escape key").frame;
    a = down(CGRectGetMaxX(esc)+9,CGRectGetMidY(esc)); EXPECT(@"+1b"); settle(.08); up(a,.1); EXPECT(@"-1b");
    assert(![deck hitTest:CGPointMake(CGRectGetMaxX(esc)+40,CGRectGetMidY(esc)) withEvent:nil]);
    // every way to lose a touch lets go at once
    a = press(@"W key"); cancel(a); EXPECT(@"+57 -57");
    a = press(@"W key"); press(@"Left Shift key"); [deck releaseAll]; EXPECT(@"+57 +a0 -57 -a0"); nothingHeld();
}
static void checkLost(void) {
    [deck releaseAll]; [sent setString:@""];
    void (^ways[])(void) = {
        ^{ [deck releaseAll]; }, ^{ deck.layout = [DaisyDeck preset:@"wasd"]; }, ^{ deck.layout = nil; }, ^{ deck.editing = YES; deck.editing = NO; }, ^{ deck.hidden = YES; deck.hidden = NO; },
        ^{ [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationWillResignActiveNotification object:nil]; },
        ^{ deck.safe = CGRectInset(deck.safe,1,1); }, ^{ [deck removeItems:@[item(@"W key")]]; }, ^{ UIView *v = deck.superview; [deck removeFromSuperview]; [v addSubview:deck]; }};
    for (size_t n=0; n<sizeof ways/sizeof *ways; n++) {
        deck.layout = [DaisyDeck preset:@"wasd"]; [sent setString:@""];
        Finger *a = press(@"W key"); EXPECT(@"+57");
        ways[n](); if (sent.length != 3) fprintf(stderr,"way %zu\n",n); EXPECT(@"-57"); nothingHeld();
        go(a,300,300); up(a,.1); settle(.03); EXPECT(@"");              // the finger is still there and does nothing
        deck.layout = [DaisyDeck preset:@"wasd"];
        Finger *t = padDown(0,0); up(t,.05); [sent setString:@""]; t = padDown(0,0); [sent setString:@""];     // a drag with the trackpad
        if (n == 6) continue;
        ways[n](); if (n != 7) EXPECT(@"-1"); else { [deck releaseAll]; EXPECT(@"-1"); }
        go(t,20,20); up(t,.1); settle(.03); EXPECT(@"");
    }
    // a key that stays down
    deck.layout = @{@"items":@[@{@"type":@"key",@"key":@"Shift",@"toggle":@YES,@"wide":@{@"x":@.3,@"y":@.5}},@{@"type":@"key",@"key":@"W",@"wide":@{@"x":@.6,@"y":@.5}}]};
    Finger *a = press(@"Left Shift key"); up(a,.1); settle(.2); EXPECT(@"+a0"); assert(deck.held && [item(@"Left Shift key").accessibilityValue isEqual:@"Down"]);
    a = press(@"W key"); go(a,mid(@"Left Shift key").x,mid(@"Left Shift key").y); settle(.08); up(a,.1); EXPECT(@"+57 -57");     // sliding over it changes nothing
    a = press(@"Left Shift key"); EXPECT(@"-a0"); up(a,.1); nothingHeld();
    a = press(@"Left Shift key"); up(a,.1); [deck releaseAll]; EXPECT(@"+a0 -a0"); nothingHeld();
    // a deck that goes away with a key down
    @autoreleasepool {
        DaisyDeck *other = [[DaisyDeck alloc] initWithFrame:deck.frame], *mine = deck;
        [mine.superview addSubview:other]; other.safe = mine.safe; other.layout = [DaisyDeck preset:@"wasd"];
        deck = other; press(@"W key"); [other removeFromSuperview]; deck = mine; other = nil;
    }
    EXPECT(@"+57 -57");
}
static void checkPad(void) {
    for (mode=1; mode<=2; mode++) {
        deck.layout = [DaisyDeck preset:@"wasd"]; settle(.05); [sent setString:@""]; doubles = 0; now += 5;
        Finger *a = padDown(-40,0);
        wentX = wentY = 0; slide(a,60,0,10); double slow = wentX; assert(slow > 60 && !wentY);
        up(a,.05); settle(.1); EXPECT(@"");                               // a movement is no click
        now += 1; a = padDown(-60,0); wentX = 0; go(a,a.point.x+20,a.point.y); go(a,a.point.x+60,a.point.y); assert(wentX > 60*1.6*(mode == 1 ? 1.8 : 1.3)); up(a,.1);   // quick: farther
        now += 1; wentX = wentY = 0;
        a = padDown(0,0); go(a,a.point.x+3,a.point.y+2); up(a,.08); settle(.12); EXPECT(@"+1 -1"); assert(!wentX && !wentY);          // a tap clicks where the pointer is
        now += 1; a = padDown(0,0); up(a,.05); settle(.1); now += .05; a = padDown(4,0); up(a,.05); settle(.1); EXPECT(@"+1 -1 +1 -1"); assert(doubles == 1);
        now += 1; a = padDown(0,0); up(a,.05); settle(.06); now += .05; a = padDown(0,0); EXPECT(@"+1 -1 +1");                         // tap, and down again: drags
        wentX = 0; slide(a,50,0,8); assert(wentX > 50); settle(.05); EXPECT(@""); up(a,.05); EXPECT(@"-1");
        // two fingers: a right click, in either order of lifting
        for (int n=0; n<2; n++) {
            now += 1; a = padDown(-30,0); now += .03; Finger *b = padDown(30,0); wentX = 0;
            up(n ? a : b,.1); up(n ? b : a,.02); settle(.1); EXPECT(@"+2 -2"); assert(!wentX);
        }
        now += 1; a = padDown(-30,-20); Finger *b = padDown(30,-20); wentX = wentY = 0;                                                    // and the wheel
        for (int i=0; i<10; i++) { go(a,a.point.x,a.point.y+8); go(b,b.point.x,b.point.y+8); }
        assert([sent hasPrefix:@"w1 w1"] && !wentY); [sent setString:@""];
        up(a,.05); go(b,b.point.x+40,b.point.y); up(b,.05); settle(.1); EXPECT(@""); assert(!wentX);
        // a finger that rests drags, but not where the game holds the pointer
        now += 1; a = padDown(0,0); settle(.5); EXPECT(mode == 1 ? @"+1" : @""); wentX = 0; slide(a,30,0,5); assert(wentX > 20); up(a,.6); settle(.1); EXPECT(mode == 1 ? @"-1" : @"");
        // the buttons along the edge hold and move
        CGRect r = item(@"Trackpad").frame;
        now += 1; a = down(r.origin.x+30,CGRectGetMaxY(r)-10); EXPECT(@"+1"); wentY = 0; slide(a,0,-60,8); assert(wentY < -50); settle(.08); up(a,.1); EXPECT(@"-1");
        a = down(CGRectGetMaxX(r)-30,CGRectGetMaxY(r)-10); EXPECT(@"+2");
        b = down(CGRectGetMidX(r),CGRectGetMidY(r)); wentX = 0; slide(b,-40,0,8); assert(wentX < -30); settle(.08); up(a,.1); EXPECT(@"-2"); up(b,.1);
        // one thumb holds W and another button while the other looks
        now += 1; a = press(@"W key"); Finger *c = press(@"Left click"); b = padDown(0,0); wentX = 0; slide(b,30,0,6); assert(wentX > 20); settle(.05); EXPECT(@"+57 +1");
        up(b,.05); settle(.2); EXPECT(@"");
        // a tap while the button is held by another finger lets nothing go
        now += 1; b = padDown(0,0); up(b,.05); settle(.2); EXPECT(@""); up(c,.1); EXPECT(@"-1"); up(a,.1); EXPECT(@"-57");
        now += 1; a = padDown(0,0); cancel(a); settle(.1); EXPECT(@"");
    }
    mode = 1;
    deck.layout = [DaisyDeck preset:@"mouse"]; [sent setString:@""];
    Finger *a = press(@"Wheel up"); EXPECT(@"w1"); settle(.6); assert(sent.length > 4); up(a,.1); [sent setString:@""]; settle(.2); EXPECT(@"");
    Event *mouse = [Event new]; mouse.buttonMask = UIEventButtonMaskPrimary;
    assert(![deck hitTest:mid(@"Trackpad") withEvent:(id)mouse] && [deck hitTest:mid(@"Left click") withEvent:(id)mouse]);
    // the arrow is where the game's pointer is, and only where the game shows one
    UIView *arrow = [deck valueForKey:@"_pointer"];
    {
        [deck point]; assert(!arrow.hidden && fabs(arrow.frame.origin.x-98.5) < .1);
        mode = 0; [deck point]; assert(arrow.hidden); mode = 2; [deck point]; assert(arrow.hidden); mode = 1;
    }
}
static void checkLayouts(void) {
    id bad[] = {@{}, @{@"items":@7}, @{@"items":@{}}, @[@1], @"text", @{@"version":@99,@"items":@[@1,@"x",NSNull.null,@[],@{}]},
        @{@"items":@[@{@"type":@"key"},@{@"type":@"key",@"key":@"Nope",@"wide":@{@"x":@.5,@"y":@.5}},@{@"type":@"key",@"key":@7,@"wide":@{@"x":@.5,@"y":@.5}},@{@"type":@"key",@"key":@"W",@"wide":@"here"},
            @{@"type":@"key",@"key":@"W",@"wide":@{@"x":@"left",@"y":@.5}},@{@"type":@[],@"key":@"W"},@{@"type":@"pad"}]}};
    for (size_t i=0; i<sizeof bad/sizeof *bad; i++) { deck.layout = bad[i]; assert(deck.empty && !deck.layout && ![deck hitTest:CGPointMake(300,200) withEvent:nil]); }
    deck.layout = @{@"items":@[@{@"type":@"pad",@"speed":@(NAN),@"zones":@-4,@"tap":@"no",@"wide":@{@"x":@(INFINITY),@"y":@-3,@"w":@1e30,@"h":@(NAN)}},
        @{@"type":@"key",@"key":@"W",@"group":@1e18,@"toggle":@{},@"wide":@{@"left":@-5,@"bottom":@1e9,@"w":@0}},@{@"type":@"mouse",@"key":@"Wheel Up",@"toggle":@YES,@"narrow":@{@"x":@.5,@"y":@.5}}]};
    assert([deck.layout[@"items"] count] == 3 && !item(@"Wheel up")->toggle);
    for (DeckItem *i in [deck valueForKey:@"_items"]) assert(CGRectContainsRect(CGRectInset(deck.safe,1.9,1.9),i.frame));
    NSMutableArray *many = [NSMutableArray array];
    for (int i=0; i<500; i++) [many addObject:@{@"type":@"key",@"key":@"W",@"wide":@{@"x":@.5,@"y":@.5}}];
    deck.layout = @{@"items":many}; assert([deck.layout[@"items"] count] == MostItems);
    // every key and button has a name of its own, and what is written is read back the same
    many = [NSMutableArray array];
    for (int i=0; i<Keys; i++) { assert(find(keys,Keys,@(keys[i].name)) == keys+i); for (int j=0; j<i; j++) assert(keys[j].vk != keys[i].vk); }
    for (NSString *name in [DaisyDeck presets]) {
        NSDictionary *p = [DaisyDeck preset:name];
        assert([NSPropertyListSerialization propertyList:p isValidForFormat:NSPropertyListXMLFormat_v1_0] && [DaisyDeck titleOf:name].length);
        deck.layout = p; assert([deck.layout isEqual:p]);
        NSData *file = [NSPropertyListSerialization dataWithPropertyList:p format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
        deck.layout = [NSPropertyListSerialization propertyListWithData:file options:0 format:NULL error:nil]; assert([deck.layout isEqual:p]);
    }
    assert(![DaisyDeck preset:@"other"]);
}
// The presets on real safe areas: nothing overlaps, nothing is outside or too small.
static const CGSize screens[] = {{734,372},{667,375},{568,320},{320,560},{393,734},{375,627},{430,839},{1194,790},{834,1150},{1366,980},{744,1089},{507,1004},{844-94,369}};
static void checkScreens(void) {
    for (size_t n=0; n<sizeof screens/sizeof *screens; n++) for (NSString *name in [DaisyDeck presets]) {
        deck.safe = CGRectMake(20,10,screens[n].width,screens[n].height); deck.layout = [DaisyDeck preset:name];
        NSArray<DeckItem *> *all = [deck valueForKey:@"_items"];
        for (DeckItem *i in all) {
            CGRect r = i.frame;
            if (!CGRectContainsRect(deck.safe,r) || r.size.width < 31 || r.size.height < 31 || (screens[n].width > 370 && screens[n].height > 340 && r.size.width < 37)) { fprintf(stderr,"%s on %.0fx%.0f: %s is at %s\n",name.UTF8String,screens[n].width,screens[n].height,[i title].UTF8String,NSStringFromCGRect(r).UTF8String); abort(); }
            for (DeckItem *o in all) if (o != i && CGRectIntersectsRect(CGRectInset(r,1,1),o.frame)) {
                fprintf(stderr,"%s on %.0fx%.0f: %s covers %s\n",name.UTF8String,screens[n].width,screens[n].height,[i title].UTF8String,[o title].UTF8String); abort(); }
        }
    }
    deck.safe = CGRectMake(20,10,734,372);
}
static void checkEditor(void) {
    deck.layout = nil; deck.editing = YES; changes = choices = 0;
    [deck addCluster:@[@"W",@"A",@"S",@"D"]]; assert(changes == 1 && deck.tools && deck.tools.frame.size.width == 272);
    assert(fabs(mid(@"W key").x-mid(@"S key").x) < .1 && fabs(mid(@"S key").y-mid(@"W key").y-[deck unit]) < .1 && fabs(mid(@"D key").x-mid(@"S key").x-[deck unit]) < .1);
    [deck addKind:DeckPad key:NULL]; [deck addKind:DeckKey key:find(keys,Keys,@"Space")]; [deck addKind:DeckMouse key:buttons];
    assert(changes == 4);
    NSArray<DeckItem *> *all = [deck valueForKey:@"_items"];
    for (DeckItem *i in all) for (DeckItem *o in all) assert(o == i || !CGRectIntersectsRect(i.frame,o.frame));
    // a tap chooses and moves nothing; a drag moves the group, and the game gets nothing
    CGPoint w = mid(@"W key"), d = mid(@"D key"); NSDictionary *before = deck.layout;
    Finger *a = down(w.x,w.y); up(a,.1); assert([deck.layout isEqual:before]);
    a = down(w.x,w.y); slide(a,60,-70,10); assert(((CAShapeLayer *)[deck valueForKey:@"_outline"]).path); up(a,.1);
    assert(hypot(mid(@"W key").x-w.x-60,mid(@"W key").y-w.y+70) < 9 && fabs((mid(@"D key").x-d.x)-(mid(@"W key").x-w.x)) < .1);
    a = press(@"W key"); slide(a,-3000,3000,20); up(a,.1); for (DeckItem *i in all) assert(CGRectContainsRect(deck.safe,i.frame));    // never out of the screen
    assert(fabs(mid(@"D key").x-mid(@"S key").x-[deck unit]) < .1);                                                              // and in its shape
    EXPECT(@"");
    // it snaps beside another
    CGRect space = item(@"Space key").frame; a = press(@"Left click"); CGRect l = item(@"Left click").frame;
    go(a,a.point.x+6,a.point.y); go(a,a.point.x-6+CGRectGetMaxX(space)+4-l.origin.x+3,a.point.y+space.origin.y-l.origin.y+2); up(a,.1);
    l = item(@"Left click").frame; assert(fabs(l.origin.x-CGRectGetMaxX(space)-4) < .1 && fabs(l.origin.y-space.origin.y) < .1);
    // the corner resizes, the slider resizes a group about its middle
    CGPoint c = CGPointMake(CGRectGetMaxX(l)+4,CGRectGetMaxY(l)+4); a = down(c.x,c.y); slide(a,[deck unit],0,8); up(a,.1);
    assert(fabs(item(@"Left click").frame.size.width-l.size.width-[deck unit]) < 7 && fabs(item(@"Left click").frame.origin.x-l.origin.x) < .1 && fabs(item(@"Left click").frame.size.height-l.size.height) < .1);
    a = press(@"W key"); slide(a,150,-60,8); up(a,.1); CGFloat gap = mid(@"D key").x-mid(@"S key").x;
    UISlider *size = [deck valueForKey:@"_size"]; size.value = log(1.5); [deck sized]; [deck drop]; assert(fabs(mid(@"D key").x-mid(@"S key").x-1.5*gap) < 1);
    for (int i=0; i<40; i++) { size.value = log(3); [deck sized]; } for (DeckItem *i in all) assert(CGRectContainsRect(deck.safe,i.frame));
    // options
    a = press(@"Space key"); up(a,.1); [deck flipToggle]; assert(item(@"Space key")->toggle && [deck.layout[@"items"] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"toggle == YES"]].count == 1);
    a = press(@"Trackpad"); up(a,.1); assert(deck.tools.frame.size.height == 112 && [[deck menu] children].count == 4);
    UISlider *s = [UISlider new]; s.minimumValue = -10; s.maximumValue = 10; s.value = 9; [deck speed:s]; assert(item(@"Trackpad")->speed == fastest);
    int n = (int)all.count; [deck removeChosen]; assert((int)all.count == n-1 && !deck.tools);
    [deck unchoose]; assert(choices > 5);
    // it stays where it is on this screen and has a sensible place on the other, which does not change this one
    NSDictionary *wide = deck.layout; CGPoint here = mid(@"Space key");
    deck.safe = CGRectMake(0,60,393,734); for (DeckItem *i in all) assert(CGRectContainsRect(deck.safe,i.frame));
    a = press(@"Space key"); slide(a,10,-80,8); up(a,.1);
    deck.safe = CGRectMake(20,10,734,372); assert(hypot(mid(@"Space key").x-here.x,mid(@"Space key").y-here.y) < .1 && ![deck.layout isEqual:wide]);
    // VoiceOver
    DeckItem *space2 = item(@"Space key"); here = space2.center; assert(space2.accessibilityCustomActions.count == 7);
    [space2 accessibilityActivate]; assert(deck.tools);
    UIAccessibilityCustomAction *left = space2.accessibilityCustomActions[0]; assert([left.name isEqual:@"Move left"] && left.actionHandler(left) && space2.center.x < here.x);
    // Cancel: the old layout, while the editor is still open
    deck.layout = before; assert([deck.layout isEqual:before] && !deck.tools);
    a = press(@"W key"); deck.editing = NO; go(a,10,10); up(a,.1); EXPECT(@"");
    a = press(@"W key"); EXPECT(@"+57"); settle(.08); up(a,.1); EXPECT(@"-57");
    assert([item(@"W key") accessibilityActivate]); settle(.1); EXPECT(@"+57 -57");
}
// What can be added: every key once, none on top of another, and big enough to hit.
static void checkPicker(void) {
    deck.layout = nil; deck.editing = YES;
    DeckPicker *p = [DeckPicker new]; p.deck = deck;
    // One page each for the keyboard and the mouse, and no gamepad where the game has none
    UISegmentedControl *part = ([p loadViewIfNeeded], [p valueForKey:@"_part"]); assert(part.numberOfSegments == 2 && !part.selectedSegmentIndex);
    for (int n=0; n<2; n++) {
        part.selectedSegmentIndex = n; [p turn]; p.view.frame = CGRectMake(0,0,734,372); [p.view layoutIfNeeded];
        int keys = 0, others = 0;
        for (UIButton *b in [p valueForKey:@"_keys"]) keys += !b.hidden;
        for (UIButton *b in [p valueForKey:@"_other"]) others += !b.hidden;
        assert(keys == (n ? 0 : Keys) && others == (n ? 1+Buttons : 2));
    }
    part.selectedSegmentIndex = 0; [p turn];
    for (int n=0; n<3; n++) {
        CGSize s = (CGSize[]){{734,372},{393,760},{1024,700}}[n];
        p.view.frame = CGRectMake(0,0,s.width,s.height); [p.view setNeedsLayout]; [p.view layoutIfNeeded];
        NSArray<UIButton *> *all = [p valueForKey:@"_keys"]; assert(all.count == Keys);
        for (UIButton *b in all) {
            assert(b.frame.size.width >= 27 && b.frame.size.height >= 37 && b.accessibilityLabel.length);
            CGSize room = ((UIScrollView *)b.superview).contentSize; assert(CGRectGetMaxX(b.frame) <= room.width && CGRectGetMaxY(b.frame) <= room.height+.1);
            for (UIButton *o in all) assert(o == b || o.superview != b.superview || !CGRectIntersectsRect(b.frame,o.frame));
        }
    }
    UIButton *q = ((NSArray *)[p valueForKey:@"_keys"])[28]; assert([q.currentTitle isEqual:@"Q"]);
    [p key:q]; assert(!deck.empty && q.accessibilityTraits & UIAccessibilityTraitSelected); [p key:q]; assert(deck.empty);
    [p cluster:nil]; [p cluster:nil]; assert([deck.layout[@"items"] count] == 4);
    deck.editing = NO;
}
static void picture(NSString *folder, NSString *name, UIView *of) {
    UIImage *i = [[[UIGraphicsImageRenderer alloc] initWithSize:of.bounds.size] imageWithActions:^(UIGraphicsImageRendererContext *c) {
        [ink(0x4b6b8a,1) setFill]; UIRectFill(of.bounds); [of.layer renderInContext:c.CGContext]; }];
    [UIImagePNGRepresentation(i) writeToFile:[folder stringByAppendingPathComponent:name] atomically:YES];
}
static void pictures(NSString *folder) {
    for (int n=0; n<4; n++) for (NSString *name in [DaisyDeck presets]) {
        CGSize s = (CGSize[]){{734,372},{393,734},{1194,790},{834,1150}}[n];
        deck.frame = CGRectMake(0,0,s.width,s.height); deck.safe = deck.bounds; deck.layout = [DaisyDeck preset:name];
        Finger *a = nil, *b = nil; if (n < 2 && [name isEqual:@"wasd"]) { a = press(@"W key"); CGRect r = item(@"Trackpad").frame; b = down(r.origin.x+20,CGRectGetMaxY(r)-8); }
        [deck.layer layoutIfNeeded]; picture(folder,[NSString stringWithFormat:@"%@-%.0f.png",name,s.width],deck); [deck releaseAll]; (void)a; (void)b;
    }
    deck.frame = CGRectMake(0,0,734,372); deck.safe = deck.bounds; deck.layout = [DaisyDeck preset:@"wasd"]; deck.editing = YES;
    for (int n=0; n<3; n++) {
        CGSize s = (CGSize[]){{734,372},{393,760},{1024,560}}[n];
        DeckPicker *p = [DeckPicker new]; p.deck = deck; p.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        p.view.frame = CGRectMake(0,0,s.width,s.height); [p.view layoutIfNeeded]; picture(folder,[NSString stringWithFormat:@"picker-%.0f.png",s.width],p.view);
    }
    Finger *a = press(@"W key"); up(a,.1); picture(folder,@"editor.png",deck); deck.editing = NO;
}

int main(int argc, char **argv) { @autoreleasepool {
    sent = [NSMutableString string];
    UIView *root = [[UIView alloc] initWithFrame:CGRectMake(0,0,774,392)];
    deck = [[DaisyDeck alloc] initWithFrame:root.bounds];
    [root addSubview:deck];
    deck.haptics = NO; deck.safe = CGRectMake(20,10,734,372);
    deck.changed = ^{ changes++; }; deck.chose = ^{ choices++; };
    assert(deck.empty && !deck.held && !deck.layout && ![deck hitTest:CGPointMake(100,100) withEvent:nil]);
    [deck releaseAll]; EXPECT(@"");
    checkKeys(); checkLost(); checkPad(); checkLayouts(); checkScreens(); checkEditor(); checkPicker();
    deck.opacity = .1; deck.layout = [DaisyDeck preset:@"wasd"]; Finger *a = press(@"W key"); assert(fabs(item(@"W key").alpha-.5) < .01 && fabs(item(@"A key").alpha-.1) < .01); up(a,.1); assert(fabs(item(@"W key").alpha-.1) < .01);
    deck.opacity = .84;
    if (argc > 1) pictures(@(argv[1]));
    puts("the deck: ok");
} return 0; }
